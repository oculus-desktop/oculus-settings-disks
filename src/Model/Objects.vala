/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Plain descriptions of drives and volumes, built from UDisks by Parser. No GTK and no D-Bus calls here. */

/* A block device: a whole disk, a partition, or the unlocked contents of an encrypted one */
public class Disks.Volume : Object {
    public string path = "";
    public string device = "";
    public string drive_path = "";
    public uint64 size = 0;
    public bool read_only = false;
    public string usage = "";
    public string fstype = "";
    public string version = "";
    public string label = "";
    public string uuid = "";
    public string[] mount_points = {};
    public uint64 filesystem_size = 0;
    public bool has_filesystem = false;
    public bool encrypted = false;
    public string cleartext_path = "";
    public string backing_path = "";
    public bool swap_active = false;
    public string loop_backing_file = "";
    public bool has_fstab = false;
    public bool has_crypttab = false;

    public bool is_partition = false;
    public uint number = 0;
    public uint64 offset = 0;
    public string partition_type = "";
    public string table_path = "";
    public bool is_container = false;
    public bool is_contained = false;

    public string table_type = "";

    public Volume? cleartext = null;

    /* The volume that holds the files: the unlocked one for an encrypted volume */
    public unowned Volume content () {
        return cleartext != null ? cleartext : this;
    }

    public bool mounted {
        get { return content ().mount_points.length > 0; }
    }

    /* One file per filesystem UUID that the game launchers may use, wherever it is mounted (oculus-disks-helper games-drive) */
    public const string GAMES_DIR = "/etc/oculus/game-drives.d";

    /* Game launchers may use this filesystem wherever it is mounted */
    public bool is_games_drive = false;

    /*
     * Whether UDisks has something to undo before the volume can go. Asking it to when there is
     * nothing costs an extra password prompt, for changing the system configuration.
     */
    public bool in_use {
        get { return mounted || cleartext != null || has_fstab || has_crypttab || content ().has_fstab; }
    }

    public bool locked {
        get { return encrypted && cleartext == null; }
    }
}

public enum Disks.HealthState {
    UNAVAILABLE,
    GOOD,
    WARNING,
    FAILING
}

public class Disks.Health : Object {
    public HealthState state = UNAVAILABLE;
    public bool nvme = false;
    public double temperature_kelvin = 0;
    public uint64 power_on_seconds = 0;
    public string selftest_status = "";
    public int selftest_percent_remaining = -1;
    public uint64 updated = 0;

    public bool testing {
        get { return selftest_status == "inprogress"; }
    }
}

public class Disks.Drive : Object {
    public string path = "";
    public string vendor = "";
    public string model = "";
    public string serial = "";
    public uint64 size = 0;
    public bool removable = false;
    public bool media_removable = false;
    public bool media_available = true;
    public bool ejectable = false;
    public bool can_power_off = false;
    public bool optical = false;
    public string connection_bus = "";
    public int rotation_rate = 0;
    /* What the card or stick in the drive is, and what the drive can take: "flash_sd", "thumb"… */
    public string media = "";
    public string[] media_compatibility = {};
    public bool nvme = false;
    public bool is_loop = false;
    public Health health = new Health ();

    /* The block device of the whole drive, and its partitions in disk order */
    public Volume? block = null;
    public GenericArray<Volume> partitions = new GenericArray<Volume> ();

    public bool is_external {
        get { return removable || media_removable || connection_bus == "usb" || connection_bus == "sdio"; }
    }

    /* The icon for the kind of device: elementary's, or ours where it has none that tells them apart */
    public unowned string icon_name {
        get {
            if (is_loop) {
                return "media-optical";
            }

            if (is_external) {
                /* A card reader may have nothing in it, so what it takes counts too */
                if (is_card) {
                    return "media-flash";
                }

                if (connection_bus == "usb") {
                    /* Sticks take their storage with them; disks in USB cases do not */
                    return media_removable || media == "thumb" ? "drive-removable-media-usb" : "oculus-drive-usb";
                }

                return "drive-removable-media";
            }

            /* UDisks reports 0 for solid state, and -1 for a disk spinning at an unknown rate */
            if (nvme) {
                return "oculus-drive-nvme";
            }

            return rotation_rate == 0 ? "drive-harddisk-solidstate" : "drive-harddisk";
        }
    }

    private bool is_card {
        get {
            /* Soldered eMMC storage says it takes MMC, but nothing can be removed from it */
            if (!removable && !media_removable) {
                return false;
            }

            if (connection_bus == "sdio" || media.has_prefix ("flash")) {
                return true;
            }

            if (!media_available && media_removable) {
                return true;
            }

            foreach (unowned var kind in media_compatibility) {
                if (kind.has_prefix ("flash")) {
                    return true;
                }
            }

            return false;
        }
    }

    public string table_type {
        owned get { return block != null ? block.table_type : ""; }
    }

    public string name {
        owned get {
            var text = "%s %s".printf (vendor, model).strip ();
            if (text != "") {
                return text;
            }

            if (is_loop && block != null) {
                return Path.get_basename (block.loop_backing_file);
            }

            return block != null ? block.device : path;
        }
    }

    /* Volumes the user can act on: the partitions, or the whole drive when it has no partition table */
    public GenericArray<Volume> volumes () {
        if (table_type != "") {
            return partitions;
        }

        var list = new GenericArray<Volume> ();
        if (block != null && media_available && (block.usage != "" || block.size > 0)) {
            list.add (block);
        }

        return list;
    }
}

public class Disks.Snapshot : Object {
    public GenericArray<Drive> drives = new GenericArray<Drive> ();
    public HashTable<string, Volume> volumes = new HashTable<string, Volume> (str_hash, str_equal);

    public unowned Drive? drive (string path) {
        for (uint i = 0; i < drives.length; i++) {
            if (drives[i].path == path) {
                return drives[i];
            }
        }

        return null;
    }
}
