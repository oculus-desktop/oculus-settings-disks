/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Turns the reply of UDisks' GetManagedObjects (a{oa{sa{sv}}}) into a Snapshot */
namespace Disks.Parser {
    private const string PREFIX = "org.freedesktop.UDisks2.";

    private class Properties {
        private Variant? dict;

        public Properties (Variant interfaces, string name) {
            dict = interfaces.lookup_value (name.has_prefix ("org.") ? name : PREFIX + name, VariantType.VARDICT);
        }

        public bool exists {
            get { return dict != null; }
        }

        private Variant? get (string key) {
            return dict == null ? null : dict.lookup_value (key, null);
        }

        public string text (string key) {
            var value = get (key);
            return value == null ? "" : value.get_string ();
        }

        /* UDisks sends paths as NUL-terminated byte arrays */
        public string bytes (string key) {
            var value = get (key);
            return value == null ? "" : value.get_bytestring ();
        }

        public string[] bytes_list (string key) {
            string[] list = {};
            var value = get (key);
            if (value != null) {
                for (size_t i = 0; i < value.n_children (); i++) {
                    list += value.get_child_value (i).get_bytestring ();
                }
            }

            return list;
        }

        public string[] strings (string key) {
            var value = get (key);
            return value == null ? new string[0] : value.dup_strv ();
        }

        public bool flag (string key) {
            var value = get (key);
            return value != null && value.get_boolean ();
        }

        public uint64 number (string key) {
            var value = get (key);
            if (value == null) {
                return 0;
            }

            switch (value.get_type_string ()) {
                case "t": return value.get_uint64 ();
                case "x": return (uint64) value.get_int64 ();
                case "u": return value.get_uint32 ();
                case "i": return (uint64) value.get_int32 ();
                case "q": return value.get_uint16 ();
                default: return 0;
            }
        }

        public double real (string key) {
            var value = get (key);
            return value == null ? 0 : value.get_double ();
        }

        /* An object path, where "/" means none */
        public string link (string key) {
            var path = text (key);
            return path == "/" ? "" : path;
        }

        public bool has_configuration (string kind) {
            var value = get ("Configuration");
            if (value == null) {
                return false;
            }

            for (size_t i = 0; i < value.n_children (); i++) {
                if (value.get_child_value (i).get_child_value (0).get_string () == kind) {
                    return true;
                }
            }

            return false;
        }

        public size_t length (string key) {
            var value = get (key);
            return value == null ? 0 : value.n_children ();
        }
    }

    private static Drive parse_drive (string path, Variant interfaces, Properties p) {
        var drive = new Drive ();
        drive.path = path;
        drive.vendor = p.text ("Vendor");
        drive.model = p.text ("Model");
        drive.serial = p.text ("Serial");
        drive.size = p.number ("Size");
        drive.removable = p.flag ("Removable");
        drive.media_removable = p.flag ("MediaRemovable");
        drive.media_available = p.flag ("MediaAvailable");
        drive.ejectable = p.flag ("Ejectable");
        drive.can_power_off = p.flag ("CanPowerOff");
        /* An empty disc drive says so only in what it can read */
        drive.optical = p.flag ("Optical");
        foreach (unowned var kind in p.strings ("MediaCompatibility")) {
            drive.optical = drive.optical || kind.has_prefix ("optical");
        }
        drive.media = p.text ("Media");
        drive.media_compatibility = p.strings ("MediaCompatibility");
        drive.nvme = new Properties (interfaces, "NVMe.Controller").exists;
        drive.connection_bus = p.text ("ConnectionBus");
        drive.rotation_rate = (int) p.number ("RotationRate");

        var ata = new Properties (interfaces, "Drive.Ata");
        var nvme = new Properties (interfaces, "NVMe.Controller");
        var health = drive.health;
        if (ata.exists && ata.flag ("SmartSupported") && ata.flag ("SmartEnabled")) {
            health.updated = ata.number ("SmartUpdated");
            health.temperature_kelvin = ata.real ("SmartTemperature");
            health.power_on_seconds = ata.number ("SmartPowerOnSeconds");
            health.selftest_status = ata.text ("SmartSelftestStatus");
            health.selftest_percent_remaining = (int) ata.number ("SmartSelftestPercentRemaining");
            if (health.updated != 0) {
                if (ata.flag ("SmartFailing")) {
                    health.state = FAILING;
                } else if ((int64) ata.number ("SmartNumBadSectors") > 0 || (int) ata.number ("SmartNumAttributesFailing") > 0) {
                    health.state = WARNING;
                } else {
                    health.state = GOOD;
                }
            }
        } else if (nvme.exists) {
            health.nvme = true;
            health.updated = nvme.number ("SmartUpdated");
            health.temperature_kelvin = nvme.number ("SmartTemperature");
            health.power_on_seconds = nvme.number ("SmartPowerOnHours") * 3600;
            health.selftest_status = nvme.text ("SmartSelftestStatus");
            health.selftest_percent_remaining = (int) nvme.number ("SmartSelftestPercentRemaining");
            if (health.updated != 0) {
                health.state = nvme.length ("SmartCriticalWarning") > 0 ? HealthState.FAILING : HealthState.GOOD;
            }
        }

        return drive;
    }

    private static Volume parse_volume (string path, Variant interfaces, Properties block) {
        var volume = new Volume ();
        volume.path = path;
        volume.device = block.bytes ("PreferredDevice");
        if (volume.device == "") {
            volume.device = block.bytes ("Device");
        }

        volume.drive_path = block.link ("Drive");
        volume.size = block.number ("Size");
        volume.read_only = block.flag ("ReadOnly");
        volume.usage = block.text ("IdUsage");
        volume.fstype = block.text ("IdType");
        volume.version = block.text ("IdVersion");
        volume.label = block.text ("IdLabel");
        volume.uuid = block.text ("IdUUID");
        volume.is_games_drive = volume.uuid != "" && !volume.uuid.contains ("/")
            && FileUtils.test (Path.build_filename (Volume.GAMES_DIR, volume.uuid), FileTest.EXISTS);
        volume.backing_path = block.link ("CryptoBackingDevice");
        volume.has_fstab = block.has_configuration ("fstab");
        volume.has_crypttab = block.has_configuration ("crypttab");

        var partition = new Properties (interfaces, "Partition");
        if (partition.exists) {
            volume.is_partition = true;
            volume.number = (uint) partition.number ("Number");
            volume.offset = partition.number ("Offset");
            volume.size = partition.number ("Size");
            volume.partition_type = partition.text ("Type").down ();
            volume.table_path = partition.link ("Table");
            volume.is_container = partition.flag ("IsContainer");
            volume.is_contained = partition.flag ("IsContained");
        }

        var table = new Properties (interfaces, "PartitionTable");
        if (table.exists) {
            volume.table_type = table.text ("Type");
        }

        var filesystem = new Properties (interfaces, "Filesystem");
        if (filesystem.exists) {
            volume.has_filesystem = true;
            volume.mount_points = filesystem.bytes_list ("MountPoints");
            volume.filesystem_size = filesystem.number ("Size");
        }

        volume.encrypted = new Properties (interfaces, "Encrypted").exists;
        volume.swap_active = new Properties (interfaces, "Swapspace").flag ("Active");
        volume.loop_backing_file = new Properties (interfaces, "Loop").bytes ("BackingFile");

        return volume;
    }

    public static Snapshot parse (Variant objects) {
        var snapshot = new Snapshot ();

        for (size_t i = 0; i < objects.n_children (); i++) {
            var entry = objects.get_child_value (i);
            var path = entry.get_child_value (0).get_string ();
            var interfaces = entry.get_child_value (1);

            var drive = new Properties (interfaces, "Drive");
            if (drive.exists) {
                snapshot.drives.add (parse_drive (path, interfaces, drive));
            }

            var block = new Properties (interfaces, "Block");
            if (block.exists) {
                snapshot.volumes[path] = parse_volume (path, interfaces, block);
            }
        }

        snapshot.volumes.foreach ((path, volume) => {
            if (volume.backing_path != "") {
                var backing = snapshot.volumes[volume.backing_path];
                if (backing != null) {
                    backing.cleartext = volume;
                    volume.drive_path = backing.drive_path;
                }
            }
        });

        var loops = new GenericArray<Drive> ();
        snapshot.volumes.foreach ((path, volume) => {
            if (volume.backing_path != "") {
                return;
            }

            unowned Drive? drive = snapshot.drive (volume.drive_path);
            if (drive == null) {
                /* A disk image or a homed home: a loop device with something in it */
                if (volume.loop_backing_file == "" || volume.is_partition || volume.size == 0) {
                    return;
                }

                var loop = new Drive ();
                loop.path = path;
                loop.is_loop = true;
                loop.size = volume.size;
                loop.block = volume;
                loops.add (loop);
            } else if (volume.is_partition) {
                drive.partitions.add (volume);
            } else {
                drive.block = volume;
            }
        });

        for (uint i = 0; i < loops.length; i++) {
            var loop = loops[i];
            snapshot.volumes.foreach ((path, volume) => {
                if (volume.is_partition && volume.table_path == loop.path) {
                    loop.partitions.add (volume);
                }
            });
            snapshot.drives.add (loop);
        }

        for (uint i = 0; i < snapshot.drives.length; i++) {
            snapshot.drives[i].partitions.sort_with_data ((a, b) => a.offset < b.offset ? -1 : (a.offset > b.offset ? 1 : 0));
        }

        snapshot.drives.sort_with_data ((a, b) => {
            var rank_a = a.is_loop ? 2 : (a.is_external ? 1 : 0);
            var rank_b = b.is_loop ? 2 : (b.is_external ? 1 : 0);
            return rank_a != rank_b ? rank_a - rank_b : strcmp (a.path, b.path);
        });

        return snapshot;
    }
}
