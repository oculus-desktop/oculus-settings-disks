/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * The page's UDisks calls from a command line, for trying them in a throwaway virtual machine. Never installed.
 * Partitions are named by device node.
 */

Disks.UDisksClient client;

unowned Disks.Drive? drive_of (string device) {
    var drives = client.snapshot.drives;
    for (uint i = 0; i < drives.length; i++) {
        if (drives[i].block != null && drives[i].block.device == device) {
            return drives[i];
        }
    }

    return null;
}

Disks.Volume volume_of (string device) throws Error {
    Disks.Volume? found = null;
    client.snapshot.volumes.foreach ((path, volume) => {
        if (volume.device == device) {
            found = volume;
        }
    });
    if (found == null) {
        throw new IOError.NOT_FOUND ("No %s", device);
    }

    return found;
}

async void run (string[] args) throws Error {
    client = new Disks.UDisksClient ();
    yield client.connect_bus ();

    switch (args[1]) {
        case "list":
            var drives = client.snapshot.drives;
            for (uint i = 0; i < drives.length; i++) {
                var drive = drives[i];
                print ("%s [%s] %s protected=%s health=%s\n", drive.name, drive.block != null ? drive.block.device : "-",
                       drive.table_type, (client.protection.drive_reason (drive) != null).to_string (),
                       drive.health.state.to_string ());
                var segments = Disks.Layout.segments (drive);
                for (uint j = 0; j < segments.length; j++) {
                    var segment = segments[j];
                    if (segment.free) {
                        print ("    free %s\n", segment.size.to_string ());
                        continue;
                    }

                    var volume = segment.volume;
                    print ("    %s %s %s locked=%s mounted=%s fstab=%s protected=%s\n", volume.device,
                           segment.size.to_string (), volume.content ().fstype, volume.locked.to_string (),
                           volume.mounted ? volume.content ().mount_points[0] : "-",
                           volume.content ().has_fstab.to_string (),
                           (client.protection.volume_reason (volume) != null).to_string ());
                }
            }

            break;
        case "table":
            yield client.create_table (drive_of (args[2]), "gpt");
            break;
        case "create":
            unowned var drive = drive_of (args[2]);
            var segments = Disks.Layout.segments (drive);
            var gap = segments[0];
            for (uint i = 0; i < segments.length; i++) {
                if (segments[i].free) {
                    gap = segments[i];
                }
            }

            var size = args[3] == "rest" ? gap.size : uint64.parse (args[3]) * Disks.Layout.MIB;
            yield client.create_partition (drive, gap.offset, size, args[4], args[5], args.length > 6 ? args[6] : null);
            break;
        case "format":
            yield client.format (volume_of (args[2]), args[3], args[4], args.length > 5 ? args[5] : null);
            break;
        case "delete":
            yield client.delete_partition (volume_of (args[2]));
            break;
        case "mount":
            yield client.mount (volume_of (args[2]));
            break;
        case "unmount":
            yield client.unmount (volume_of (args[2]));
            break;
        case "unlock":
            yield client.unlock (volume_of (args[2]), args[3]);
            break;
        case "lock":
            yield client.lock (volume_of (args[2]));
            break;
        case "rename":
            yield client.set_label (volume_of (args[2]), args[3]);
            break;
        case "resize":
            var volume = volume_of (args[2]);
            var target = uint64.parse (args[3]) * Disks.Layout.MIB;
            var method = Disks.Filesystems.resize_method (
                client.resize_capabilities (volume.content ().fstype), volume.mounted, target < volume.size,
                client.protection.volume_reason (volume) != null
            );
            print ("method=%s\n", method.to_string ());
            yield client.resize (volume, target, method, args.length > 4 ? args[4] : "");
            break;
        case "startup":
            if (args[3] == "on") {
                yield client.add_startup_mount (volume_of (args[2]));
            } else {
                yield client.remove_configuration (volume_of (args[2]).content (), "fstab");
            }

            break;
        case "tpm-crypttab":
            yield client.add_tpm_crypttab (volume_of (args[2]));
            break;
    }
}

int main (string[] args) {
    var loop = new MainLoop ();
    var status = 0;
    run.begin (args, (obj, res) => {
        try {
            run.end (res);
        } catch (Error e) {
            printerr ("error: %s\n", e.message);
            status = 1;
        }

        loop.quit ();
    });
    loop.run ();
    return status;
}
