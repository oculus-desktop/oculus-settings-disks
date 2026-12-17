/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* What the running system depends on. A protected volume is never unmounted, formatted or deleted. */
public class Disks.Protection : Object {
    private const string[] SYSTEM_MOUNTS = {
        "/", "/sysroot", "/var", "/etc", "/usr", "/boot", "/boot/efi", "/efi", "/home", "/var/home",
        /* The installation medium, which the live system still reads */
        "/run/initramfs/live"
    };
    private const string EFI_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";
    private const string BIOS_BOOT_TYPE = "21686148-6449-6e6f-744e-656564454649";

    private HashTable<string, string> volumes = new HashTable<string, string> (str_hash, str_equal);
    private HashTable<string, string> drives = new HashTable<string, string> (str_hash, str_equal);

    private static bool is_system_mount (string mount) {
        /* /var/home/<user> is a homed home. Data drives go under /var/mnt or /run/media. */
        return mount in SYSTEM_MOUNTS || mount.has_prefix ("/var/home/") || mount.has_prefix ("/home/");
    }

    private void protect (Snapshot snapshot, Volume volume, string reason) {
        if (volumes.contains (volume.path)) {
            return;
        }

        volumes[volume.path] = reason;
        if (volume.drive_path != "") {
            drives[volume.drive_path] = reason;
        }

        /* Everything this volume sits on */
        if (volume.backing_path != "") {
            var backing = snapshot.volumes[volume.backing_path];
            if (backing != null) {
                protect (snapshot, backing, reason);
            }
        }

        if (volume.table_path != "") {
            var table = snapshot.volumes[volume.table_path];
            if (table != null) {
                volumes[table.path] = reason;
                if (table.loop_backing_file != "") {
                    drives[table.path] = reason;
                }
            }
        }

        if (volume.loop_backing_file != "") {
            drives[volume.path] = reason;
        }
    }

    public Protection (Snapshot snapshot) {
        var system = _("This computer is running from it");
        var home = _("It holds a home folder");

        snapshot.volumes.foreach ((path, volume) => {
            foreach (unowned var mount in volume.mount_points) {
                if (is_system_mount (mount)) {
                    protect (snapshot, volume, mount.has_prefix ("/var/home/") ? home : system);
                }
            }

            if (volume.swap_active) {
                protect (snapshot, volume, _("It is in use as swap"));
            }

            if (volume.loop_backing_file.has_suffix (".home")) {
                protect (snapshot, volume, home);
            }
        });

        /* The EFI partition is often not mounted, so it is recognised by its type on the system drive */
        snapshot.volumes.foreach ((path, volume) => {
            if ((volume.partition_type == EFI_TYPE || volume.partition_type == BIOS_BOOT_TYPE)
                && drives.contains (volume.drive_path)) {
                protect (snapshot, volume, _("This computer starts from it"));
            }
        });
    }

    public string? volume_reason (Volume volume) {
        return volumes[volume.path] ?? (volume.cleartext != null ? volumes[volume.cleartext.path] : null);
    }

    /* Why the partition table of a drive must not be replaced */
    public string? drive_reason (Drive drive) {
        return drives[drive.path];
    }
}
