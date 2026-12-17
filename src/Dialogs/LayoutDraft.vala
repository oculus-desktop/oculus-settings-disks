/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * The layouts offered on the installation medium: a whole drive for Oculus Desktop, or room for it beside
 * what is there. Nothing is written until the dialog's button is pressed.
 */
namespace Disks.LayoutDraft {
    private const double GB = 1000 * 1000 * 1000;

    private static unowned string role_title (Proposal.Role role) {
        switch (role) {
            case EFI: return _("Startup (EFI)");
            case BOOT: return _("Boot");
            case ROOT: return _("System");
            default: return _("Data");
        }
    }

    /* The proposal as the partition bar shows drives */
    private static GenericArray<Layout.Segment> preview (Proposal proposal) {
        var segments = new GenericArray<Layout.Segment> ();
        for (uint i = 0; i < proposal.parts.length; i++) {
            var segment = new Layout.Segment ();
            segment.volume = new Disks.Volume () { label = role_title (proposal.parts[i].role) };
            segment.offset = proposal.offset_of (i);
            segment.size = proposal.size_of (proposal.parts[i]);
            segments.add (segment);
        }

        return segments;
    }

    /* Replaces everything on a drive with the layout the dialog ends with, or null if it was closed */
    public async Proposal? edit (Gtk.Window? window, UDisksClient client, Drive drive) {
        var proposal = Proposal.whole_drive (drive.size);
        var dialog = new FormDialog (
            window, _("Default layout for %s").printf (drive.name),
            _("Creating it erases everything on this drive (%s). This cannot be undone.").printf (format_size (drive.size)),
            drive.icon_name, _("Erase and Create"), true
        );

        var bar = new PartitionBar () { width_request = 360, natural_width = 340 };
        var rows = new Gtk.Box (VERTICAL, 6);
        var problem = new Gtk.Label ("") { wrap = true, xalign = 0, max_width_chars = 40 };
        problem.add_css_class (Granite.CssClass.WARNING);
        var add = new Gtk.Button.with_label (_("Add Partition")) { halign = START };
        dialog.add_widget (bar);
        dialog.add_widget (rows);
        dialog.add_widget (add);
        dialog.add_widget (problem);

        var root_size = new GenericArray<Gtk.Label> ();
        /* Sizes and the preview follow an edit; the rows are only rebuilt when one comes, goes or moves */
        VoidFunc refresh = () => {
            bar.update (preview (proposal), client.protection, drive.size);
            unowned var why = proposal.problem ();
            problem.label = why ?? "";
            problem.visible = why != null;
            dialog.can_accept = why == null;
            for (uint i = 0; i < proposal.parts.length; i++) {
                if (proposal.parts[i].role == ROOT) {
                    root_size[0].label = format_size (proposal.size_of (proposal.parts[i]));
                }
            }
        };

        VoidFunc rebuild = null;
        rebuild = () => {
            while (rows.get_first_child () != null) {
                rows.remove (rows.get_first_child ());
            }

            root_size.remove_range (0, root_size.length);
            for (uint i = 0; i < proposal.parts.length; i++) {
                rows.append (part_row (client, proposal, i, root_size, refresh, rebuild));
            }

            refresh ();
        };
        add.clicked.connect (() => {
            proposal.add_data (8 * Proposal.GIB);
            rebuild ();
        });
        rebuild ();

        var accepted = yield dialog.ask ();
        /* The closures hold each other */
        rebuild = null;
        return accepted ? proposal : null;
    }

    private delegate void VoidFunc ();

    private static Gtk.Widget part_row (
        UDisksClient client, Proposal proposal, uint index, GenericArray<Gtk.Label> root_size,
        VoidFunc refresh, VoidFunc rebuild
    ) {
        var part = proposal.parts[index];
        var row = new Gtk.Box (HORIZONTAL, 6);
        row.append (new Gtk.Label (role_title (part.role)) { xalign = 0, hexpand = true });

        if (part.role == ROOT) {
            string[] types = {};
            string[] titles = {};
            foreach (unowned var type in Proposal.ROOT_TYPES) {
                if (client.can_format (type)) {
                    types += type;
                    titles += Filesystems.title (type);
                }
            }

            var dropdown = new Gtk.DropDown.from_strings (titles);
            for (uint i = 0; i < types.length; i++) {
                if (types[i] == part.fstype) {
                    dropdown.selected = i;
                }
            }

            dropdown.notify["selected"].connect (() => part.fstype = types[dropdown.selected]);
            var size = new Gtk.Label ("") { width_chars = 9, xalign = 1 };
            root_size.add (size);
            row.append (dropdown);
            row.append (size);
        } else {
            var size = new Gtk.SpinButton.with_range (0.1, 100000, 0.1) { digits = 2, value = part.size / GB };
            size.value_changed.connect (() => {
                part.size = (uint64) (size.value * GB) / Proposal.MIB * Proposal.MIB;
                refresh ();
            });
            /* Shown in GB, but the sizes it starts with stay exact until changed */
            row.append (size);
            row.append (new Gtk.Label (_("GB")));
        }

        var up = new Gtk.Button.from_icon_name ("go-up-symbolic") {
            tooltip_text = _("Move up"), sensitive = index > 0
        };
        up.clicked.connect (() => {
            proposal.move_up (index);
            rebuild ();
        });
        var remove = new Gtk.Button.from_icon_name ("list-remove-symbolic") {
            tooltip_text = _("Remove"), sensitive = part.role == DATA
        };
        remove.clicked.connect (() => {
            proposal.parts.remove_index (index);
            rebuild ();
        });
        row.append (up);
        row.append (remove);
        return row;
    }

    /*
     * How much of the drive Oculus Desktop gets, beside the system that is there. `notes` says why something
     * on it cannot be made smaller.
     */
    public async Alongside.Room? share (
        Gtk.Window? window, Drive drive, GenericArray<Alongside.Room> rooms, string notes, out uint64 wanted
    ) {
        wanted = 0;
        uint64 maximum = 0;
        for (uint i = 0; i < rooms.length; i++) {
            maximum = uint64.max (maximum, rooms[i].maximum);
        }

        if (maximum < Proposal.MINIMUM) {
            var none = new FormDialog (
                window, _("Not enough room on %s").printf (drive.name),
                _("Oculus Desktop needs %s. At most %s can be freed here.")
                    .printf (format_size (Proposal.MINIMUM), format_size (maximum)) + (notes == "" ? "" : "\n\n" + notes),
                "dialog-warning", _("OK"), false
            );
            yield none.ask ();
            return null;
        }

        var dialog = new FormDialog (
            window, _("Install alongside on %s").printf (drive.name),
            _("Choose how much room Oculus Desktop gets. What is already on the drive is kept.")
                + (notes == "" ? "" : "\n\n" + notes),
            drive.icon_name, _("Create"), false
        );

        /* Start with free space as it is, or with half of what can be given up */
        var suggested = Proposal.MINIMUM;
        for (uint i = 0; i < rooms.length; i++) {
            suggested = uint64.max (suggested, rooms[i].free);
        }

        if (suggested == Proposal.MINIMUM) {
            suggested = uint64.max (Proposal.MINIMUM, uint64.min (maximum, maximum / 2));
        }

        var minimum = Math.ceil (Proposal.MINIMUM / GB * 10) / 10;
        var adjustment = new Gtk.Adjustment (suggested / GB, minimum, double.max (minimum, maximum / GB), 1, 10, 0);
        var scale = new Gtk.Scale (HORIZONTAL, adjustment) { width_request = 360, draw_value = false };
        var spin = new Gtk.SpinButton (adjustment, 1, 1);
        var effect = new Gtk.Label ("") { wrap = true, xalign = 0, max_width_chars = 40 };
        dialog.add_field (_("Space for Oculus Desktop (GB)"), spin);
        dialog.add_widget (scale);
        dialog.add_widget (effect);

        Alongside.Room? room = null;
        uint64 size = 0;
        VoidFunc refresh = () => {
            /* The ends of the slider are exact sizes that the rounding to GB must not overshoot */
            size = uint64.min (maximum, uint64.max (Proposal.MINIMUM, (uint64) (adjustment.value * GB)));
            room = Alongside.best (rooms, size);
            dialog.can_accept = room != null;
            if (room == null) {
                effect.label = "";
            } else if (room.shrink != null && size > room.free) {
                effect.label = _("%s will be made smaller, from %s to %s. Its files are kept, but back up anything important first.")
                    .printf (
                        DrivePage.volume_title (room.shrink), format_size (room.shrink.size),
                        format_size (room.shrunk_size (size))
                    );
                if (room.shrink.fstype == "ntfs") {
                    effect.label += " " + _("Windows checks the drive the next time it starts. If you turn BitLocker back on later, Windows may ask for its recovery key when started from the boot menu.");
                }
            } else {
                effect.label = _("Free space is used. Nothing already on the drive is changed.");
            }
        };
        adjustment.value_changed.connect (() => refresh ());
        refresh ();

        if (!(yield dialog.ask ())) {
            return null;
        }

        wanted = size;
        return room;
    }
}
