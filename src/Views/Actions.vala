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
        return volume.has_crypttab || volume.content ().has_fstab;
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
            yield client.create_partition (drive, offset, size, form.fstype, form.label, form.passphrase);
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

        var maximum = grow == NOT_SUPPORTED ? volume.size : Layout.maximum_size (drive, volume);
        var minimum = volume.size;
        if (shrink != NOT_SUPPORTED) {
            var overhead = volume.size - volume.content ().size;
            minimum = uint64.min (volume.size, Filesystems.minimum_size (used, total, protected_volume) + overhead);
        }

        var notes = _("The partition can only change at its end.");
        if (shrink == OFFLINE_AFTER_UNMOUNT || grow == OFFLINE_AFTER_UNMOUNT) {
            notes += " " + _("The volume will be unmounted while it is resized.");
        }

        var dialog = new FormDialog (
            window (), _("Resize %s").printf (volume.device), notes, "drive-harddisk", _("Resize"), false
        );
        var size = new Gtk.SpinButton.with_range ((double) minimum / GB, (double) maximum / GB, 1) {
            digits = 2,
            value = (double) volume.size / GB
        };
        dialog.add_field (_("Size (GB)"), size);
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

        if (target == volume.size || (target > volume.size && grow == NOT_SUPPORTED)) {
            return;
        }

        var method = target < volume.size ? shrink : grow;
        if (start_work ()) {
            try {
                yield client.resize (volume, target, method, passphrase.text);
            } catch (Error e) {
                failed (_("Could not resize the volume"), e);
            }

            yield finish_work ();
        }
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
