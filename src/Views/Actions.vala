/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* What the buttons do: ask, carry out, and say what went wrong */
public class Disks.Actions : Object {
    private const uint64 GB = 1000 * 1000 * 1000;

    public UDisksClient client { get; construct; }
    public weak Gtk.Widget parent { get; construct; }
    /* True while something is being changed, so the page takes no second request */
    public bool busy { get; private set; default = false; }
    /* What is taking a while, for the page to say beside a spinner; empty when nothing is */
    public string working { get; private set; default = ""; }

    /* Drive path to whether it can encrypt by itself (1) and already does (2) */
    private HashTable<string, int> opal = new HashTable<string, int> (str_hash, str_equal);

    public delegate void Work ();

    public Actions (UDisksClient client, Gtk.Widget parent) {
        Object (client: client, parent: parent);
    }

    private unowned Gtk.Window? window () {
        return parent.get_root () as Gtk.Window;
    }

    private bool start_work () {
        if (busy) {
            return false;
        }

        busy = true;
        return true;
    }

    private void failed (string failure, Error e) {
        /* A password prompt the user closed is not a failure to report */
        if (!(e is IOError.CANCELLED) && !e.message.contains ("NotAuthorizedDismissed")) {
            show_error (failure, e.message);
        }
    }

    private async void finish_work () {
        yield client.reload ();
        busy = false;
    }

    private void show_error (string title, string details) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (title, details, "dialog-error", CLOSE) {
            transient_for = window (),
            modal = true
        };
        dialog.response.connect (() => dialog.destroy ());
        dialog.present ();
        /* Or the title, being selectable, shows up selected */
        dialog.get_widget_for_response (Gtk.ResponseType.CLOSE).grab_focus ();
    }

    private async bool confirm (string title, string description, string accept) {
        var dialog = new FormDialog (window (), title, description, "dialog-warning", accept, true);
        return yield dialog.ask ();
    }

    private async string? ask_passphrase (string title, string description, string accept, bool twice = false) {
        var dialog = new FormDialog (window (), title, description, "dialog-password", accept, false);
        var entry = new Gtk.PasswordEntry () { show_peek_icon = true, activates_default = true };
        var again = new Gtk.PasswordEntry ();
        dialog.add_field (_("Passphrase"), entry);
        if (twice) {
            dialog.add_field (_("Confirm passphrase"), again);
        }

        dialog.can_accept = false;
        entry.changed.connect (() => dialog.can_accept = entry.text != "" && (!twice || entry.text == again.text));
        again.changed.connect (() => dialog.can_accept = entry.text != "" && entry.text == again.text);
        return (yield dialog.ask ()) ? entry.text : null;
    }

    public async void mount (Volume volume) {
        if (start_work ()) {
            try {
                yield client.mount (volume);
            } catch (Error e) {
                failed (_("Could not mount the volume"), e);
            }

            yield finish_work ();
        }
    }

    public async void unmount (Volume volume) {
        if (start_work ()) {
            try {
                yield client.unmount (volume);
            } catch (Error e) {
                failed (_("Could not unmount the volume"), e);
            }

            yield finish_work ();
        }
    }

    public async void unlock (Volume volume) {
        var passphrase = yield ask_passphrase (_("Unlock %s").printf (volume.device), "", _("Unlock"));
        if (passphrase != null) {
            if (start_work ()) {
                try {
                    yield client.unlock (volume, passphrase);
                } catch (Error e) {
                    failed (_("Could not unlock the volume"), e);
                }

                yield finish_work ();
            }
        }
    }

    public async void lock_volume (Volume volume) {
        if (start_work ()) {
            try {
                yield lock_job (volume);
            } catch (Error e) {
                failed (_("Could not lock the volume"), e);
            }

            yield finish_work ();
        }
    }

    private async void lock_job (Volume volume) throws Error {
        if (volume.mounted) {
            yield client.unmount (volume);
        }

        yield client.lock (volume);
    }

    public async void change_passphrase (Volume volume) {
        var old = yield ask_passphrase (_("Current passphrase"), volume.device, _("Continue"));
        if (old == null) {
            return;
        }

        var next = yield ask_passphrase (_("New passphrase"), volume.device, _("Change Passphrase"), true);
        if (next != null) {
            if (start_work ()) {
                try {
                    yield client.change_passphrase (volume, old, next);
                } catch (Error e) {
                    failed (_("Could not change the passphrase"), e);
                }

                yield finish_work ();
            }
        }
    }

    public async void eject (Drive drive) {
        if (start_work ()) {
            try {
                yield eject_job (drive);
            } catch (Error e) {
                failed (_("Could not remove %s").printf (drive.name), e);
            }

            yield finish_work ();
        }
    }

    private async void eject_job (Drive drive) throws Error {
        var name = drive.name;
        yield client.eject (drive);
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            _("Safe to remove"), _("%s can be unplugged now.").printf (name), "dialog-information", CLOSE
        ) { transient_for = window (), modal = true };
        dialog.response.connect (() => dialog.destroy ());
        dialog.present ();
        /* Or the title, being selectable, shows up selected */
        dialog.get_widget_for_response (Gtk.ResponseType.CLOSE).grab_focus ();
    }

    public async void rename (Volume volume) {
        var content = volume.content ();
        var dialog = new FormDialog (window (), _("Rename volume"), volume.device, "drive-harddisk", _("Rename"), false);
        var entry = new Gtk.Entry () {
            text = content.label,
            max_length = (int) Filesystems.label_limit (content.fstype),
            activates_default = true
        };
        dialog.add_field (_("Name"), entry);
        if (yield dialog.ask ()) {
            if (start_work ()) {
                try {
                    yield client.set_label (volume, entry.text);
                } catch (Error e) {
                    failed (_("Could not rename the volume"), e);
                }

                yield finish_work ();
            }
        }
    }

    /* 0: cannot; 1: can encrypt by itself; 2: already does. Asks the helper once per drive. */
    public async int opal_state (Drive drive) {
        if (drive.block == null || drive.is_loop || !drive.media_available) {
            return 0;
        }

        if (!(drive.path in opal)) {
            var state = 0;
            try {
                var status = yield Helper.run ({ "opal-status", drive.block.device });
                if (status.get_boolean_member ("enabled")) {
                    state = 2;
                } else if (status.get_boolean_member ("supported")) {
                    state = 1;
                }
            } catch (Error e) {
                debug ("No self-encryption status: %s", e.message);
            }

            opal[drive.path] = state;
        }

        return opal[drive.path];
    }

    public async void format (Drive drive, Volume volume) {
        var hardware_possible = (yield opal_state (drive)) == 1;
        var dialog = new FormDialog (
            window (), _("Format %s?").printf (volume.device),
            _("Everything on this volume (%s on %s) will be erased.").printf (format_size (volume.size), drive.name),
            "dialog-warning", _("Format"), true
        );
        var form = new VolumeForm (dialog, client, drive, hardware_possible);
        if (yield dialog.ask ()) {
            if (start_work ()) {
                try {
                    yield format_job (volume, form);
                } catch (Error e) {
                    failed (_("Could not format the volume"), e);
                }

                yield finish_work ();
            }
        }
    }

    /*
     * A volume with startup entries takes several changes that each need a password, so the helper
     * makes them all in one go. Without entries UDisks only asks once.
     */
    private static bool has_entries (Volume volume) {
        /* The helper also forgets the volume's game-drive flag */
        return volume.has_crypttab || volume.content ().has_fstab || volume.content ().is_games_drive;
    }

    /*
     * Unmounts and locks a volume. UDisks refuses to remove one that is still open, and asking it to
     * tear it down does not unmount it.
     */
    private async void release (Volume volume) throws Error {
        if (volume.mounted) {
            yield client.unmount (volume);
        }

        if (volume.cleartext != null) {
            yield client.lock (volume);
        }
    }

    private async void format_job (Volume volume, VolumeForm form) throws Error {
        if (form.hardware) {
            yield Helper.run (
                { "format-opal", volume.device, form.fstype, form.label },
                "%s\n%s\n".printf (form.passphrase, form.admin_password)
            );
        } else if (has_entries (volume)) {
            yield Helper.run (
                { "format", volume.device, form.fstype, form.label }, (form.passphrase ?? "") + "\n"
            );
        } else {
            yield release (volume);
            yield client.format (volume, form.fstype, form.label, form.passphrase);
        }

        if (form.partition_type != "" && volume.is_partition) {
            yield client.set_partition_type (volume, form.partition_type);
        }
    }

    public async void erase_drive (Drive drive) {
        var dialog = new FormDialog (
            window (), _("Erase %s?").printf (drive.name),
            _("Every partition and file on this drive (%s) will be erased. This cannot be undone.")
                .printf (format_size (drive.size)),
            "dialog-warning", _("Erase Drive"), true
        );
        var type = new Gtk.DropDown.from_strings ({
            _("GPT (recommended)"), _("MBR (for old devices)")
        });
        dialog.add_field (_("Partition table"), type);
        if (yield dialog.ask ()) {
            var table = type.selected == 0 ? "gpt" : "dos";
            if (start_work ()) {
                try {
                    yield erase_job (drive, table);
                } catch (Error e) {
                    failed (_("Could not erase the drive"), e);
                }

                yield finish_work ();
            }
        }
    }

    public async void default_layout (Drive drive) {
        var proposal = yield LayoutDraft.edit (window (), client, drive);
        if (proposal == null || !start_work ()) {
            return;
        }

        try {
            yield client.create_table (drive, "gpt");
            yield client.reload ();
            yield create_proposal (drive.path, proposal);
        } catch (Error e) {
            failed (_("Could not create the layout. The drive has been erased, and may hold some of the new partitions."), e);
        }

        yield finish_work ();
    }

    private async void create_proposal (string drive_path, Proposal proposal) throws Error {
        for (uint i = 0; i < proposal.parts.length; i++) {
            var part = proposal.parts[i];
            unowned var drive = client.snapshot.drive (drive_path);
            if (drive == null) {
                throw new IOError.NOT_FOUND (_("The drive is gone"));
            }

            string label = "", type = "";
            switch (part.role) {
                case EFI:
                    label = "EFI";
                    type = Filesystems.EFI_PARTITION_TYPE;
                    break;
                case BOOT:
                    label = "boot";
                    break;
                case ROOT:
                    label = "oculus-root";
                    break;
                default:
                    break;
            }

            yield client.create_partition (
                drive, proposal.offset_of (i), proposal.size_of (part), part.fstype, label, null, type,
                Proposal.partition_name (part.role)
            );
        }
    }

    /* Whether a Windows that was not shut down fully still counts on its volume staying as it is */
    private static bool hibernated (string mount_point) {
        var file = File.new_for_path (Path.build_filename (mount_point, "hiberfil.sys"));
        try {
            var stream = file.read ();
            var header = new uint8[4];
            stream.read (header);
            return (header[0] | 0x20) == 'h' && (header[1] | 0x20) == 'i' && (header[2] | 0x20) == 'b';
        } catch (Error e) {
            return false;
        }
    }

    /* Free space, and what could be made smaller to leave more of it */
    private async GenericArray<Alongside.Room> find_rooms (Drive drive, StringBuilder notes) {
        var rooms = new GenericArray<Alongside.Room> ();
        var segments = Layout.segments (drive);
        for (uint i = 0; i < segments.length; i++) {
            var segment = segments[i];
            if (segment.free) {
                rooms.add (new Alongside.Room () { free_start = segment.offset, free = segment.size });
                continue;
            }

            var volume = segment.volume;
            if (volume.fstype == "BitLocker") {
                notes.append (_("A Windows drive is protected by BitLocker. Turn BitLocker off in Windows to make it smaller.") + "\n");
                continue;
            }

            if (volume.encrypted || volume.fstype == "LVM2_member" || volume.fstype == "xfs") {
                notes.append (_("%s stays as it is: encrypted, LVM and XFS volumes cannot be made smaller here.")
                    .printf (DrivePage.volume_title (volume)) + "\n");
                continue;
            }

            /* Small ones are recovery and startup partitions, which are not worth touching */
            if (!Alongside.can_shrink (volume.fstype) || volume.size < 8 * Proposal.GIB
                || client.protection.volume_reason (volume) != null) {
                continue;
            }

            Filesystems.ResizeMethod shrink, grow;
            resize_methods (volume, out shrink, out grow);
            if (shrink == NOT_SUPPORTED) {
                continue;
            }

            try {
                /* The used space decides how small it can get, and it is only known while mounted */
                var mounted_here = !volume.mounted;
                if (mounted_here) {
                    yield client.mount (volume);
                }

                unowned var current = client.snapshot.volumes[volume.path];
                var content = current != null ? current : volume;
                uint64 used, total;
                yield usage (content, out used, out total);
                var asleep = volume.fstype == "ntfs" && hibernated (content.mount_points[0]);
                if (mounted_here) {
                    yield client.unmount (content);
                }

                if (asleep) {
                    notes.append (_("Windows was not shut down fully. Turn off “fast startup”, then shut Windows down.") + "\n");
                    continue;
                }

                var room = new Alongside.Room () {
                    shrink = volume,
                    smallest = Filesystems.minimum_size (used, total, false)
                };
                if (i + 1 < segments.length && segments[i + 1].free) {
                    room.free_start = segments[i + 1].offset;
                    room.free = segments[i + 1].size;
                } else {
                    room.free_start = volume.offset + volume.size;
                }

                rooms.add (room);
            } catch (Error e) {
                debug ("%s cannot be measured: %s", volume.device, e.message);
                notes.append (_("%s could not be read, so it stays as it is. Shut its system down fully and try again.")
                    .printf (DrivePage.volume_title (volume)) + "\n");
            }
        }

        return rooms;
    }

    public async void install_alongside (Drive drive) {
        if (!start_work ()) {
            return;
        }

        var drive_path = drive.path;
        var notes = new StringBuilder ();
        var rooms = yield find_rooms (drive, notes);
        uint64 wanted;
        var room = yield LayoutDraft.share (window (), drive, rooms, notes.str.strip (), out wanted);
        if (room != null) {
            try {
                var proposal = room.proposal (wanted);
                if (room.shrink != null && wanted > room.free) {
                    if (!Live.on_mains_power ()) {
                        throw new IOError.FAILED (_("Plug in the charger first"));
                    }

                    var volume = room.shrink;
                    Filesystems.ResizeMethod shrink, grow;
                    resize_methods (volume, out shrink, out grow);
                    /* First, so that a refusal leaves the drive as it was */
                    yield client.resize (volume, room.shrunk_size (wanted), shrink, "");
                    yield client.reload ();
                    unowned var smaller = client.snapshot.volumes[volume.path];
                    if (smaller == null) {
                        throw new IOError.NOT_FOUND (_("The partition is gone"));
                    }

                    /* The partition may have been rounded up to what the disk can address */
                    var start = (smaller.offset + smaller.size + Proposal.MIB - 1) / Proposal.MIB * Proposal.MIB;
                    var end = proposal.start + proposal.length;
                    proposal.start = start;
                    proposal.length = end > start ? (end - start) / Proposal.MIB * Proposal.MIB : 0;
                }

                unowned var why = proposal.problem ();
                if (why != null) {
                    throw new IOError.FAILED (why);
                }

                yield create_proposal (drive_path, proposal);
            } catch (Error e) {
                failed (_("Could not make room for Oculus Desktop"), e);
            }
        }

        yield finish_work ();
    }

    public async void add_partition (Drive drive, Layout.Segment segment) {
        var hardware_possible = (yield opal_state (drive)) == 1;
        var dialog = new FormDialog (
            window (), _("New partition"), _("On %s").printf (drive.name), drive.icon_name, _("Create"), false
        );
        var maximum = (double) segment.size / GB;
        var size = new Gtk.SpinButton.with_range (0.01, maximum, 1) { digits = 2, value = maximum };
        dialog.add_field (_("Size (GB)"), size);
        var form = new VolumeForm (dialog, client, drive, hardware_possible);
        if (yield dialog.ask ()) {
            /* The exact free size when it was left at the maximum, so rounding leaves no sliver */
            var bytes = size.value >= maximum - 0.005 ? segment.size : (uint64) (size.value * GB);
            if (start_work ()) {
                try {
                    yield create_job (drive, segment.offset, bytes, form);
                } catch (Error e) {
                    failed (_("Could not create the partition"), e);
                }

                yield finish_work ();
            }
        }
    }

    private async void create_job (Drive drive, uint64 offset, uint64 size, VolumeForm form) throws Error {
        if (!form.hardware) {
            yield client.create_partition (
                drive, offset, size, form.fstype, form.label, form.passphrase, form.partition_type
            );
            return;
        }

        /* UDisks makes the partition; the helper sets up the drive's encryption on it */
        yield client.create_partition (drive, offset, size, "empty", "", null);
        unowned var current = client.snapshot.drive (drive.path);
        for (uint i = 0; current != null && i < current.partitions.length; i++) {
            var partition = current.partitions[i];
            if (partition.offset >= offset && partition.offset < offset + size) {
                yield Helper.run (
                    { "format-opal", partition.device, form.fstype, form.label },
                    "%s\n%s\n".printf (form.passphrase, form.admin_password)
                );
                return;
            }
        }

        throw new IOError.FAILED (_("The new partition was not found"));
    }

    public async void delete_partition (Drive drive, Volume volume) {
        var accepted = yield confirm (
            _("Delete %s?").printf (volume.device),
            _("The partition (%s on %s) and everything on it will be deleted.")
                .printf (format_size (volume.size), drive.name),
            _("Delete")
        );
        if (accepted) {
            if (start_work ()) {
                try {
                    yield delete_job (volume);
                } catch (Error e) {
                    failed (_("Could not delete the partition"), e);
                }

                yield finish_work ();
            }
        }
    }

    private async void delete_job (Volume volume) throws Error {
        if (has_entries (volume)) {
            yield Helper.run ({ "delete", volume.device });
        } else {
            yield release (volume);
            yield client.delete_partition (volume);
        }
    }

    private async void erase_job (Drive drive, string table) throws Error {
        var volumes = drive.volumes ();
        for (uint i = 0; i < volumes.length; i++) {
            if (has_entries (volumes[i])) {
                yield Helper.run ({ "erase", drive.block.device, table });
                return;
            }
        }

        for (uint i = 0; i < volumes.length; i++) {
            yield release (volumes[i]);
        }

        yield client.create_table (drive, table);
    }

    /* How a volume can be made smaller and larger right now */
    public void resize_methods (
        Volume volume, out Filesystems.ResizeMethod shrink, out Filesystems.ResizeMethod grow
    ) {
        shrink = grow = NOT_SUPPORTED;
        if (volume.locked || volume.read_only || volume.is_container || !volume.content ().has_filesystem) {
            return;
        }

        var flags = client.resize_capabilities (volume.content ().fstype);
        var protected_volume = client.protection.volume_reason (volume) != null;
        shrink = Filesystems.resize_method (flags, volume.mounted, true, protected_volume);
        grow = Filesystems.resize_method (flags, volume.mounted, false, protected_volume);
    }

    private static async void usage (Volume content, out uint64 used, out uint64 total) throws Error {
        var info = yield File.new_for_path (content.mount_points[0]).query_filesystem_info_async (
            FileAttribute.FILESYSTEM_SIZE + "," + FileAttribute.FILESYSTEM_FREE
        );
        total = info.get_attribute_uint64 (FileAttribute.FILESYSTEM_SIZE);
        used = total - info.get_attribute_uint64 (FileAttribute.FILESYSTEM_FREE);
    }

    public async void resize (Drive drive, Volume volume) {
        Filesystems.ResizeMethod shrink, grow;
        resize_methods (volume, out shrink, out grow);
        var protected_volume = client.protection.volume_reason (volume) != null;

        uint64 used = 0, total = volume.size;
        var mounted_here = false;
        try {
            /* The used space decides how small it can get, and it is only known while mounted */
            if (shrink != NOT_SUPPORTED) {
                if (!volume.mounted) {
                    yield client.mount (volume);
                    mounted_here = true;
                }

                var current = client.snapshot.volumes[volume.content ().path];
                yield usage (current ?? volume.content (), out used, out total);
                if (mounted_here) {
                    yield client.unmount (volume);
                }
            }
        } catch (Error e) {
            show_error (_("Could not read the volume"), e.message);
            return;
        }

        var movable = can_move (drive, volume);
        /* Where it could start at the earliest, and end at the latest */
        var earliest = volume.offset;
        var end = volume.offset + Layout.maximum_size (drive, volume);
        var segments = Layout.segments (drive);
        for (uint i = 1; movable && i < segments.length; i++) {
            if (segments[i].volume == volume && segments[i - 1].free) {
                earliest = segments[i - 1].offset;
            }
        }

        var span = end - earliest;
        var maximum = grow == NOT_SUPPORTED ? volume.size : (movable ? span : end - volume.offset);
        var minimum = volume.size;
        if (shrink != NOT_SUPPORTED) {
            var overhead = volume.size - volume.content ().size;
            minimum = uint64.min (volume.size, Filesystems.minimum_size (used, total, protected_volume) + overhead);
        }

        var notes = movable
            ? _("Changing the free space before it moves the partition and everything on it, which takes a while.")
            : _("The partition can only change at its end.");
        if (movable || shrink == OFFLINE_AFTER_UNMOUNT || grow == OFFLINE_AFTER_UNMOUNT) {
            notes += " " + _("The volume will be unmounted while this is done.");
        }

        var dialog = new FormDialog (
            window (), (movable ? _("Resize or move %s") : _("Resize %s")).printf (volume.device), notes,
            "drive-harddisk", _("Apply"), false
        );
        var size = new Gtk.SpinButton.with_range ((double) minimum / GB, (double) maximum / GB, 1) {
            digits = 2,
            value = (double) volume.size / GB
        };
        dialog.add_field (_("Size (GB)"), size);
        var initial_before = (double) (volume.offset - earliest) / GB;
        var before = new Gtk.SpinButton.with_range (0, double.max (initial_before, (double) (span - minimum) / GB), 1) {
            digits = 2,
            value = initial_before
        };
        if (movable) {
            dialog.add_field (_("Free space before (GB)"), before);
            /* What one takes, the other cannot have */
            before.value_changed.connect (() => {
                var room = (double) span / GB - before.value;
                size.adjustment.upper = grow == NOT_SUPPORTED ? double.min (room, (double) volume.size / GB) : room;
                if (size.value > size.adjustment.upper) {
                    size.value = size.adjustment.upper;
                }
            });
        }

        initial_before = before.value;
        var passphrase = new Gtk.PasswordEntry () { show_peek_icon = true };
        if (volume.encrypted) {
            dialog.add_field (_("Passphrase"), passphrase);
        }

        if (!(yield dialog.ask ())) {
            return;
        }

        var target = (uint64) (size.value * GB) / Layout.MIB * Layout.MIB;
        if (size.value >= (double) maximum / GB - 0.005) {
            target = maximum;
        }

        /* Untouched fields change nothing, though GB with two decimals is not exact */
        if (Math.fabs (size.value - (double) volume.size / GB) < 0.005) {
            target = volume.size;
        }

        var start = volume.offset;
        if (movable && Math.fabs (before.value - initial_before) >= 0.005) {
            start = (earliest + (uint64) (before.value * GB)) / Layout.MIB * Layout.MIB;
        }

        target = uint64.min (target, (end - start) / Layout.MIB * Layout.MIB);
        if (target > volume.size && grow == NOT_SUPPORTED) {
            target = volume.size;
        }

        if (target == volume.size && start == volume.offset) {
            return;
        }

        if (start != volume.offset && !(yield confirm (
            _("Move %s?").printf (volume.device),
            _("If moving is interrupted, by a power cut or a failing drive, the files on this volume are lost. Back up anything important first. A system that starts from this volume may no longer start."),
            _("Move")
        ))) {
            return;
        }

        if (start_work ()) {
            try {
                yield resize_and_move (volume, target, start, shrink, grow, passphrase.text);
            } catch (Error e) {
                failed (_("Could not change the volume"), e);
            }

            yield finish_work ();
        }
    }

    public bool can_move (Drive drive, Volume volume) {
        return drive.table_type == "gpt" && volume.is_partition && volume.cleartext == null
            && !volume.read_only && !volume.content ().swap_active
            && client.protection.volume_reason (volume) == null;
    }

    private async Volume reloaded (Volume volume) throws Error {
        yield client.reload ();
        unowned var current = client.snapshot.volumes[volume.path];
        if (current == null) {
            throw new IOError.NOT_FOUND (_("The partition is gone"));
        }

        return current;
    }

    /* Smaller before moving, so there is less to move; larger after, when the room is behind it */
    private async void resize_and_move (
        Volume volume, uint64 target, uint64 start, Filesystems.ResizeMethod shrink,
        Filesystems.ResizeMethod grow, string passphrase
    ) throws Error {
        var current = volume;
        if (target < current.size) {
            yield client.resize (current, target, shrink, passphrase);
            current = yield reloaded (current);
        }

        if (start != current.offset) {
            if (current.mounted) {
                yield client.unmount (current);
            }

            yield Helper.run ({ "move", current.device, start.to_string () });
            current = yield reloaded (current);
        }

        if (target > current.size) {
            yield client.resize (current, target, grow, passphrase);
        }
    }

    /*
     * "Use for games": game launchers may use the partition wherever it is mounted. A launcher can only see it once it is
     * mounted, so a volume that is not gets mounted. A launcher that is already open has to be restarted.
     */
    public async void set_games_drive (Volume volume, bool enabled) {
        if (!start_work ()) {
            return;
        }

        try {
            var content = volume.content ();
            yield Helper.run ({ "games-drive", content.device, enabled ? "on" : "off" });
            if (enabled && !content.mounted) {
                yield client.mount (content);
            }

            if (enabled) {
                var dialog = new Granite.MessageDialog.with_image_from_icon_name (
                    _("Game launchers can use this volume"),
                    _("Restart any game launcher that is open to see it. Anyone using this computer can create folders on it."),
                    "dialog-information", CLOSE
                ) { transient_for = window (), modal = true };
                dialog.response.connect (() => dialog.destroy ());
                dialog.present ();
                dialog.get_widget_for_response (Gtk.ResponseType.CLOSE).grab_focus ();
            }
        } catch (IOError.CANCELLED e) {
            /* The password prompt was closed */
        } catch (Error e) {
            failed (enabled ? _("Could not let game launchers use the volume") : _("Could not stop game launchers using the volume"), e);
        }

        yield finish_work ();
    }

    public async void set_startup_mount (Volume volume, bool enabled) {
        if (!start_work ()) {
            return;
        }

        try {
            if (enabled) {
                yield client.add_startup_mount (volume);
            } else {
                yield client.remove_configuration (volume.content (), "fstab");
            }
        } catch (Error e) {
            failed (_("Could not change what is mounted at startup"), e);
        }

        yield finish_work ();
    }

    public async void set_tpm_unlock (Volume volume, bool enabled) {
        if (!enabled) {
            if (start_work ()) {
                try {
                    yield tpm_off_job (volume);
                } catch (Error e) {
                    failed (_("Could not turn off unlocking at startup"), e);
                }

                yield finish_work ();
            }
            return;
        }

        var passphrase = yield ask_passphrase (
            _("Unlock at startup with the security chip?"),
            _("No passphrase will be asked for at startup. This protects a drive that is taken out or thrown away, not one that is stolen together with the whole computer. The passphrase keeps working."),
            _("Turn On")
        );
        if (passphrase != null) {
            if (start_work ()) {
                try {
                    yield tpm_on_job (volume, passphrase);
                } catch (Error e) {
                    failed (_("Could not set up unlocking at startup"), e);
                }

                yield finish_work ();
            }
        }
    }

    private async void tpm_on_job (Volume volume, string passphrase) throws Error {
        yield Helper.run ({ "tpm-enroll", volume.device }, passphrase + "\n");
    }

    private async void tpm_off_job (Volume volume) throws Error {
        yield Helper.run ({ "tpm-remove", volume.device });
    }

    public async void replace_recovery_key (Volume volume) {
        if (!start_work ()) {
            return;
        }

        try {
            yield swap_recovery_key (volume);
        } catch (IOError.CANCELLED e) {
            // The password prompt was closed
        } catch (Error e) {
            failed (_("Could not replace the recovery key"), e);
        }

        working = "";
        yield finish_work ();
    }

    /* The "recovery" commands share one permission, so the password is asked for once */
    private async Json.Object recovery (string doing, string command, Volume volume, string input = "") throws Error {
        working = doing;
        try {
            return yield Helper.run ({ "recovery", command, volume.device }, input);
        } finally {
            working = "";
        }
    }

    private async void swap_recovery_key (Volume volume) throws Error {
        var status = yield recovery (_("Checking the recovery key…"), "status", volume);
        if (!status.get_boolean_member_with_default ("letters", false)) {
            yield confirm (
                _("Nothing to replace"),
                status.get_boolean_member_with_default ("words", false)
                    ? _("This volume’s recovery key is already made of words.")
                    : _("This volume has no recovery key made of letters."),
                _("OK")
            );
            return;
        }

        var adding = _("Adding the new key. This can take a minute…");
        Json.Object reply;
        try {
            reply = yield recovery (adding, "add", volume, "\n");
        } catch (IOError.CANCELLED e) {
            return;
        } catch (Error e) {
            /* The security chip does not open this volume */
            var current = yield ask_current_key (volume);
            if (current == null) {
                return;
            }

            reply = yield recovery (adding, "add", volume, current + "\n");
        }

        var typed = yield show_new_key (reply);
        if (typed != null) {
            yield recovery (_("Replacing the old key…"), "commit", volume, typed + "\n");
        }
    }

    private async string? ask_current_key (Volume volume) {
        var dialog = new FormDialog (
            window (), _("Current recovery key of %s").printf (volume.device),
            _("Needed once, to add the new one."), "dialog-password", _("Continue"), false
        );
        var entry = new Gtk.Entry () { activates_default = true };
        dialog.add_field (_("Recovery key"), entry);
        dialog.can_accept = false;
        entry.changed.connect (() => dialog.can_accept = entry.text.strip () != "");
        return (yield dialog.ask ()) ? entry.text.strip () : null;
    }

    /* The words that were asked for, once the person has typed them from their copy */
    private async string? show_new_key (Json.Object reply) {
        var dialog = new FormDialog (
            window (), _("Your new recovery key"),
            _("Write this down, in order, then type the words asked for below. Your old key stops working."),
            "dialog-password", _("Replace Key"), false
        );
        var words = reply.get_array_member ("words");
        var grid = new Gtk.Grid () { column_spacing = 18, row_spacing = 4 };
        var rows = (words.get_length () + 3) / 4;
        for (uint i = 0; i < words.get_length (); i++) {
            var label = new Gtk.Label ("%u. %s".printf (i + 1, words.get_string_element (i))) { xalign = 0 };
            grid.attach (label, (int) (i / rows), (int) (i % rows));
        }

        dialog.add_field (_("Recovery key"), grid);

        Gtk.Entry[] entries = {};
        var positions = reply.get_array_member ("confirm");
        for (uint i = 0; i < positions.get_length (); i++) {
            var entry = new Gtk.Entry () { activates_default = true };
            dialog.add_field (_("Word %d").printf ((int) positions.get_int_element (i)), entry);
            entries += entry;
        }

        dialog.can_accept = false;
        foreach (var entry in entries) {
            entry.changed.connect (() => {
                var complete = true;
                foreach (var other in entries) {
                    complete = complete && other.text.strip () != "";
                }

                dialog.can_accept = complete;
            });
        }

        if (!(yield dialog.ask ())) {
            return null;
        }

        string[] typed = {};
        foreach (var entry in entries) {
            typed += entry.text.strip ();
        }

        return string.joinv (" ", typed);
    }

    public async void encrypt (Volume volume) {
        var description = _("The files are kept, but back them up first: a failing drive can still lose them. A large volume takes hours.");
        if (volume.has_fstab) {
            description += " " + _("It will no longer be mounted at startup unless you turn on unlocking with the security chip.");
        }

        var passphrase = yield ask_passphrase (
            _("Encrypt %s?").printf (volume.device), description, _("Encrypt"), true
        );
        if (passphrase != null) {
            if (start_work ()) {
                try {
                    yield encrypt_job (volume, passphrase);
                } catch (Error e) {
                    failed (_("Could not encrypt the volume"), e);
                }

                yield finish_work ();
            }
        }
    }

    private async void encrypt_job (Volume volume, string passphrase) throws Error {
        yield Helper.run ({ "encrypt", volume.device }, passphrase + "\n");
    }

    public async void encrypt_system (Volume volume) {
        var accepted = yield confirm (
            _("Encrypt this computer?"),
            _("Back up your files first: a failing drive can still lose them. At the next restart you choose a passphrase on the boot screen, and it is asked for at every start until you turn on unlocking with the security chip. Keep the computer plugged in."),
            _("Encrypt at Next Restart")
        );
        if (!accepted || !start_work ()) {
            return;
        }

        var scheduled = false;
        try {
            yield Helper.run ({ "schedule-os-encrypt", volume.device });
            scheduled = true;
        } catch (Error e) {
            failed (_("Could not set up encryption"), e);
        }

        yield finish_work ();

        if (scheduled) {
            var dialog = new Granite.MessageDialog.with_image_from_icon_name (
                _("Restart to encrypt"), _("Encryption begins the next time this computer starts."),
                "system-reboot", CLOSE
            ) { transient_for = window (), modal = true };
            dialog.response.connect (() => dialog.destroy ());
            dialog.present ();
        }
    }

    public async void resume_encryption (Volume volume) {
        var passphrase = yield ask_passphrase (_("Resume encrypting %s").printf (volume.device), "", _("Resume"));
        if (passphrase != null) {
            if (start_work ()) {
                try {
                    yield resume_job (volume, passphrase);
                } catch (Error e) {
                    failed (_("Could not resume encryption"), e);
                }

                yield finish_work ();
            }
        }
    }

    private async void resume_job (Volume volume, string passphrase) throws Error {
        yield Helper.run ({ "resume", volume.device }, passphrase + "\n");
    }

    public async void factory_reset (Drive drive) {
        var dialog = new FormDialog (
            window (), _("Factory reset %s?").printf (drive.name),
            _("The drive and everything on it will be wiped. This cannot be undone. Enter the PSID printed on the drive."),
            "dialog-warning", _("Wipe Drive"), true
        );
        var psid = new Gtk.Entry ();
        dialog.add_field (_("PSID"), psid);
        dialog.can_accept = false;
        psid.changed.connect (() => dialog.can_accept = psid.text.strip () != "");
        if (yield dialog.ask ()) {
            if (start_work ()) {
                try {
                    yield reset_job (drive, psid.text.strip ());
                } catch (Error e) {
                    failed (_("Could not reset the drive"), e);
                }

                yield finish_work ();
            }
        }
    }

    private async void reset_job (Drive drive, string psid) throws Error {
        yield Helper.run ({ "factory-reset", drive.block.device }, psid + "\n");
        opal.remove (drive.path);
    }

    public async void selftest (Drive drive, bool extended) {
        if (start_work ()) {
            try {
                yield client.start_selftest (drive, extended);
            } catch (Error e) {
                failed (_("Could not start the self-test"), e);
            }

            yield finish_work ();
        }
    }

    public async void abort_selftest (Drive drive) {
        if (start_work ()) {
            try {
                yield client.abort_selftest (drive);
            } catch (Error e) {
                failed (_("Could not stop the self-test"), e);
            }

            yield finish_work ();
        }
    }

    public async void health_details (Drive drive) {
        string[] details;
        try {
            details = yield client.health_details (drive);
        } catch (Error e) {
            show_error (_("Could not read the drive’s health"), e.message);
            return;
        }

        var grid = new Gtk.Grid () { column_spacing = 12, row_spacing = 6 };
        for (var i = 0; i + 1 < details.length; i += 2) {
            var name = new Gtk.Label (details[i]) { xalign = 0, hexpand = true };
            var value = new Gtk.Label (details[i + 1]) { xalign = 1, selectable = true };
            grid.attach (name, 0, i / 2);
            grid.attach (value, 1, i / 2);
        }

        var dialog = new Granite.Dialog () { transient_for = window (), modal = true, title = drive.name };
        dialog.get_content_area ().append (new Gtk.ScrolledWindow () {
            child = grid,
            min_content_height = 320,
            min_content_width = 420,
            hscrollbar_policy = NEVER
        });
        dialog.add_button (_("Close"), Gtk.ResponseType.CLOSE);
        dialog.response.connect (() => dialog.destroy ());
        dialog.present ();
        /* Or the title, being selectable, shows up selected */
        dialog.get_widget_for_response (Gtk.ResponseType.CLOSE).grab_focus ();
    }

    public async void resize_home (Home home, Work done) {
        var dialog = new FormDialog (
            window (), _("Home folder size"),
            _("The space your files can use. It comes out of the system volume, which keeps some free for updates."),
            "user-home", _("Resize"), false
        );
        var size = new Gtk.SpinButton.with_range (
            (double) home.range.minimum / GB, (double) home.range.maximum / GB, 1
        ) { digits = 1, value = (double) home.size / GB };
        dialog.add_field (_("Size (GB)"), size);
        if (yield dialog.ask ()) {
            var target = (uint64) (size.value * GB) / Filesystems.GIB * Filesystems.GIB;
            if (start_work ()) {
                try {
                    yield home.resize (target);
                } catch (Error e) {
                    failed (_("Could not resize the home folder"), e);
                }

                yield finish_work ();
            }
            done ();
        }
    }
}
