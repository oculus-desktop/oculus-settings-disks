/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * UDisks2 over plain D-Bus: its Vala bindings lack resizing, NVMe health and the format queries. UDisks asks for an
 * administrator's password itself where one is needed.
 */
public class Disks.UDisksClient : Object {
    private const string NAME = "org.freedesktop.UDisks2";
    private const string ROOT = "/org/freedesktop/UDisks2";

    public signal void changed ();

    public Snapshot snapshot { get; private set; default = new Snapshot (); }
    public Protection protection { get; private set; }

    private DBusConnection connection;
    private uint reload_source = 0;
    private bool loading = false;
    private bool reload_again = false;
    private HashTable<string, uint64?> resize_flags = new HashTable<string, uint64?> (str_hash, str_equal);
    private HashTable<string, bool> formattable = new HashTable<string, bool> (str_hash, str_equal);

    construct {
        protection = new Protection (snapshot);
    }

    public async void connect_bus () throws Error {
        connection = yield Bus.get (SYSTEM);
        /* Only what says something changed: any other signal would reload the page for nothing */
        foreach (unowned var name in new string[] { "org.freedesktop.DBus.ObjectManager",
                                                    "org.freedesktop.DBus.Properties" }) {
            connection.signal_subscribe (NAME, name, null, null, null, DBusSignalFlags.NONE, () => queue_reload ());
        }

        foreach (unowned var fstype in Filesystems.CHOICES) {
            try {
                var reply = yield call (ROOT + "/Manager", "Manager", "CanFormat", new Variant ("(s)", fstype));
                formattable[fstype] = reply.get_child_value (0).get_child_value (0).get_boolean ();
            } catch (Error e) {
                debug ("CanFormat %s: %s", fstype, e.message);
            }
        }

        foreach (unowned var fstype in new string[] { "btrfs", "ext4", "xfs", "ntfs", "vfat" }) {
            try {
                var reply = yield call (ROOT + "/Manager", "Manager", "CanResize", new Variant ("(s)", fstype));
                var result = reply.get_child_value (0);
                if (result.get_child_value (0).get_boolean ()) {
                    resize_flags[fstype] = result.get_child_value (1).get_uint64 ();
                }
            } catch (Error e) {
                debug ("CanResize %s: %s", fstype, e.message);
            }
        }

        yield reload ();
    }

    public bool can_format (string fstype) {
        return formattable[fstype];
    }

    public uint64 resize_capabilities (string fstype) {
        var flags = resize_flags[fstype];
        return flags == null ? 0 : flags;
    }

    private void queue_reload () {
        if (reload_source != 0) {
            return;
        }

        /* One reload for a burst of signals */
        reload_source = Timeout.add (150, () => {
            reload_source = 0;
            reload.begin ();
            return Source.REMOVE;
        });
    }

    public async void reload () {
        if (loading) {
            reload_again = true;
            return;
        }

        loading = true;
        do {
            reload_again = false;
            try {
                var reply = yield connection.call (
                    NAME, ROOT, "org.freedesktop.DBus.ObjectManager", "GetManagedObjects", null,
                    new VariantType ("(a{oa{sa{sv}}})"), DBusCallFlags.NONE, -1
                );
                snapshot = Parser.parse (reply.get_child_value (0));
                protection = new Protection (snapshot);
                changed ();
            } catch (Error e) {
                warning ("Unable to list disks: %s", e.message);
            }
        } while (reload_again);

        loading = false;
    }

    private async Variant call (string path, string iface, string method, Variant? parameters) throws Error {
        try {
            /* No timeout: formatting a large drive or waiting for a password can take long */
            return yield connection.call (
                NAME, path, NAME + "." + iface, method, parameters, null,
                DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, int.MAX
            );
        } catch (Error e) {
            var name = DBusError.get_remote_error (e);
            DBusError.strip_remote_error (e);
            /* Stripped of its name, a closed password prompt would be reported as a failure */
            if (name == NAME + ".Error.NotAuthorizedDismissed") {
                throw new IOError.CANCELLED (e.message);
            }
            throw e;
        }
    }

    /* Calls that change something: the snapshot is current when they return */
    private async Variant change (string path, string iface, string method, Variant parameters) throws Error {
        var reply = yield call (path, iface, method, parameters);
        yield reload ();
        return reply;
    }

    private static Variant no_options () {
        return new VariantBuilder (VariantType.VARDICT).end ();
    }

    private static Variant options_only () {
        return new Variant.tuple ({ no_options () });
    }

    public async void mount (Volume volume) throws Error {
        yield change (volume.content ().path, "Filesystem", "Mount", options_only ());
    }

    public async void unmount (Volume volume) throws Error {
        yield change (volume.content ().path, "Filesystem", "Unmount", options_only ());
    }

    public async void unlock (Volume volume, string passphrase) throws Error {
        yield change (volume.path, "Encrypted", "Unlock", new Variant ("(s@a{sv})", passphrase, no_options ()));
    }

    public async void lock (Volume volume) throws Error {
        yield change (volume.path, "Encrypted", "Lock", options_only ());
    }

    public async void change_passphrase (Volume volume, string old_passphrase, string new_passphrase) throws Error {
        yield change (volume.path, "Encrypted", "ChangePassphrase",
                      new Variant ("(ss@a{sv})", old_passphrase, new_passphrase, no_options ()));
    }

    public async void set_label (Volume volume, string label) throws Error {
        yield change (volume.content ().path, "Filesystem", "SetLabel", new Variant ("(s@a{sv})", label, no_options ()));
    }

    private static Variant format_options (
        string fstype, string label, string? passphrase, bool tear_down = false, bool update_type = true
    ) {
        var options = new VariantBuilder (VariantType.VARDICT);
        if (label != "") {
            options.add ("{sv}", "label", new Variant.string (label));
        }

        if (Filesystems.has_owners (fstype)) {
            options.add ("{sv}", "take-ownership", new Variant.boolean (true));
        }

        if (passphrase != null) {
            options.add ("{sv}", "encrypt.passphrase", new Variant.string (passphrase));
            options.add ("{sv}", "encrypt.type", new Variant.string ("luks2"));
        }

        options.add ("{sv}", "update-partition-type", new Variant.boolean (update_type));
        if (tear_down) {
            options.add ("{sv}", "tear-down", new Variant.boolean (true));
        }

        return options.end ();
    }

    /* A volume as it is now: the caller's may be from before it was unmounted and locked */
    private Volume current (Volume volume) {
        return snapshot.volumes[volume.path] ?? volume;
    }

    public async void format (Volume volume, string fstype, string label, string? passphrase) throws Error {
        yield change (volume.path, "Block", "Format",
                      new Variant ("(s@a{sv})", fstype, format_options (fstype, label, passphrase, current (volume).in_use)));
    }

    /* Replaces everything on a drive with an empty partition table */
    public async void create_table (Drive drive, string type) throws Error {
        var options = new VariantBuilder (VariantType.VARDICT);
        var in_use = current (drive.block).in_use;
        var volumes = drive.volumes ();
        for (uint i = 0; i < volumes.length; i++) {
            in_use = in_use || current (volumes[i]).in_use;
        }

        if (in_use) {
            options.add ("{sv}", "tear-down", new Variant.boolean (true));
        }

        yield change (drive.block.path, "Block", "Format", new Variant ("(s@a{sv})", type, options.end ()));
    }

    public async void create_partition (
        Drive drive, uint64 offset, uint64 size, string fstype, string label, string? passphrase,
        string partition_type = "", string name = ""
    ) throws Error {
        yield change (drive.block.path, "PartitionTable", "CreatePartitionAndFormat", new Variant (
            "(ttss@a{sv}s@a{sv})", offset, size, partition_type, name, no_options (), fstype,
            format_options (fstype, label, passphrase, false, partition_type == "")
        ));
    }

    public async void set_partition_type (Volume volume, string type) throws Error {
        yield change (volume.path, "Partition", "SetType", new Variant ("(s@a{sv})", type, no_options ()));
    }

    public async void delete_partition (Volume volume) throws Error {
        var options = new VariantBuilder (VariantType.VARDICT);
        if (current (volume).in_use) {
            options.add ("{sv}", "tear-down", new Variant.boolean (true));
        }

        yield change (volume.path, "Partition", "Delete", new Variant.tuple ({ options.end () }));
    }

    public async void resize_filesystem (Volume volume, uint64 size) throws Error {
        yield change (volume.content ().path, "Filesystem", "Resize", new Variant ("(t@a{sv})", size, no_options ()));
    }

    public async void resize_partition (Volume volume, uint64 size) throws Error {
        yield change (volume.path, "Partition", "Resize", new Variant ("(t@a{sv})", size, no_options ()));
    }

    public async void resize_encrypted (Volume volume, uint64 size, string passphrase) throws Error {
        var options = new VariantBuilder (VariantType.VARDICT);
        if (passphrase != "") {
            options.add ("{sv}", "passphrase", new Variant.string (passphrase));
        }

        yield change (volume.path, "Encrypted", "Resize", new Variant ("(t@a{sv})", size, options.end ()));
    }

    /* Filesystem, encrypted layer and partition, in the order that keeps each inside the one around it */
    public async void resize (
        Volume volume, uint64 target, Filesystems.ResizeMethod method, string passphrase
    ) throws Error {
        var shrinking = target < volume.size;
        var overhead = volume.size - volume.content ().size;
        var was_mounted = volume.mounted;

        if (method == OFFLINE_AFTER_UNMOUNT) {
            yield unmount (volume);
        } else if (method == ONLINE_AFTER_MOUNT) {
            yield mount (volume);
        }

        Error? problem = null;
        try {
            /* resize2fs will not touch an unmounted filesystem that has been mounted since it was last checked */
            if ((method == OFFLINE || method == OFFLINE_AFTER_UNMOUNT) && volume.content ().fstype.has_prefix ("ext")) {
                yield change (volume.content ().path, "Filesystem", "Repair", options_only ());
            }

            /* The outer layers are always at least as large as what is inside them */
            if (shrinking) {
                yield resize_filesystem (volume, target - overhead);
                if (volume.encrypted) {
                    yield resize_encrypted (volume, target - overhead, passphrase);
                }

                if (volume.is_partition) {
                    yield resize_partition (volume, target);
                }
            } else {
                if (volume.is_partition) {
                    yield resize_partition (volume, target);
                }

                if (volume.encrypted) {
                    yield resize_encrypted (volume, 0, passphrase);
                }

                yield resize_filesystem (volume, 0);
            }
            /* A resized NTFS volume is marked dirty, and Linux will not mount it like that */
            if (volume.content ().fstype == "ntfs") {
                yield change (volume.content ().path, "Filesystem", "Repair", options_only ());
            }
        } catch (Error e) {
            problem = e;
        }

        /* Leave it mounted or not as it was, whether or not the resize worked */
        if (was_mounted && method == OFFLINE_AFTER_UNMOUNT) {
            yield mount (volume);
        } else if (method == ONLINE_AFTER_MOUNT) {
            yield unmount (volume);
        }

        if (problem != null) {
            throw problem;
        }
    }

    public async void eject (Drive drive) throws Error {
        var volumes = drive.volumes ();
        for (uint i = 0; i < volumes.length; i++) {
            var volume = volumes[i];
            if (volume.mounted) {
                yield call (volume.content ().path, "Filesystem", "Unmount", options_only ());
            }

            if (volume.encrypted && volume.cleartext != null) {
                yield call (volume.path, "Encrypted", "Lock", options_only ());
            }
        }

        if (drive.ejectable && drive.media_removable) {
            yield call (drive.path, "Drive", "Eject", options_only ());
        }

        if (drive.can_power_off) {
            yield call (drive.path, "Drive", "PowerOff", options_only ());
        }

        yield reload ();
    }

    private static Variant bytes (string text) {
        return new Variant.bytestring (text);
    }

    /* "Mount at startup": an fstab line by UUID. nofail, so a drive that is not there never stops the computer. */
    public async void add_startup_mount (Volume volume) throws Error {
        var content = volume.content ();
        var name = content.label != "" ? content.label : content.uuid;
        name = name.replace ("/", "-").replace (" ", "-");

        var details = new VariantBuilder (VariantType.VARDICT);
        details.add ("{sv}", "fsname", bytes ("UUID=" + content.uuid));
        /* /mnt is a symlink to /var/mnt, and systemd refuses to mount onto a symlink */
        details.add ("{sv}", "dir", bytes ("/var/mnt/" + name));
        details.add ("{sv}", "type", bytes ("auto"));
        details.add ("{sv}", "opts", bytes ("nofail,x-gvfs-show"));
        details.add ("{sv}", "freq", new Variant.int32 (0));
        details.add ("{sv}", "passno", new Variant.int32 (0));

        yield change (content.path, "Block", "AddConfigurationItem", new Variant (
            "((s@a{sv})@a{sv})", "fstab", details.end (), no_options ()
        ));
    }

    /* The crypttab line that lets the TPM unlock a volume at startup */
    public async void add_tpm_crypttab (Volume volume) throws Error {
        var details = new VariantBuilder (VariantType.VARDICT);
        details.add ("{sv}", "name", bytes ("luks-" + volume.uuid));
        details.add ("{sv}", "device", bytes ("UUID=" + volume.uuid));
        details.add ("{sv}", "passphrase-path", bytes (""));
        details.add ("{sv}", "passphrase-contents", bytes (""));
        details.add ("{sv}", "options", bytes ("tpm2-device=auto,nofail,headless=true"));

        yield change (volume.path, "Block", "AddConfigurationItem", new Variant (
            "((s@a{sv})@a{sv})", "crypttab", details.end (), no_options ()
        ));
    }

    /* Removes this volume's lines of one kind, "fstab" or "crypttab", exactly as UDisks reports them */
    public async void remove_configuration (Volume volume, string kind) throws Error {
        var reply = yield connection.call (
            NAME, volume.path, "org.freedesktop.DBus.Properties", "Get",
            new Variant ("(ss)", NAME + ".Block", "Configuration"),
            new VariantType ("(v)"), DBusCallFlags.NONE, -1
        );
        var items = reply.get_child_value (0).get_variant ();
        for (size_t i = 0; i < items.n_children (); i++) {
            var item = items.get_child_value (i);
            if (item.get_child_value (0).get_string () == kind) {
                yield call (volume.path, "Block", "RemoveConfigurationItem",
                            new Variant ("(@(sa{sv})@a{sv})", item, no_options ()));
            }
        }

        yield reload ();
    }

    private static string health_interface (Drive drive) {
        return drive.health.nvme ? "NVMe.Controller" : "Drive.Ata";
    }

    public async void start_selftest (Drive drive, bool extended) throws Error {
        yield change (drive.path, health_interface (drive), "SmartSelftestStart",
                      new Variant ("(s@a{sv})", extended ? "extended" : "short", no_options ()));
    }

    public async void abort_selftest (Drive drive) throws Error {
        yield change (drive.path, health_interface (drive), "SmartSelftestAbort", options_only ());
    }

    /* Name and value pairs for the details list */
    public async string[] health_details (Drive drive) throws Error {
        var reply = yield call (drive.path, health_interface (drive), "SmartGetAttributes", options_only ());
        var attributes = reply.get_child_value (0);
        string[] details = {};

        for (size_t i = 0; i < attributes.n_children (); i++) {
            var entry = attributes.get_child_value (i);
            if (drive.health.nvme) {
                var value = entry.get_child_value (1).get_variant ();
                details += entry.get_child_value (0).get_string ().replace ("_", " ");
                details += value.print (false);
            } else {
                /* (id, name, flags, value, worst, threshold, pretty, unit, more) */
                details += entry.get_child_value (1).get_string ().replace ("-", " ");
                details += "%d (worst %d, threshold %d)".printf (
                    entry.get_child_value (3).get_int32 (),
                    entry.get_child_value (4).get_int32 (),
                    entry.get_child_value (5).get_int32 ()
                );
            }
        }

        return details;
    }
}
