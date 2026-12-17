/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* A layout for Oculus Desktop that has not been written yet: what the partitions would be, and whether they fit */
public class Disks.Proposal : Object {
    public const uint64 MIB = 1024 * 1024;
    public const uint64 GIB = 1024 * MIB;

    /* The sizes of the installer's own default layout */
    public const uint64 EFI_SIZE = 512 * MIB;
    public const uint64 BOOT_SIZE = 1024 * MIB;
    public const uint64 ROOT_MINIMUM = 28 * GIB;
    public const uint64 MINIMUM = EFI_SIZE + BOOT_SIZE + ROOT_MINIMUM;

    /* GPT partition names, by which the installer recognises what was made here */
    public const string EFI_NAME = "Oculus EFI";
    public const string BOOT_NAME = "Oculus boot";
    public const string ROOT_NAME = "Oculus root";

    public const string[] ROOT_TYPES = { "btrfs", "xfs", "ext4" };

    public enum Role {
        EFI,
        BOOT,
        ROOT,
        DATA
    }

    public class Part : Object {
        public Role role;
        /* Ignored for the root, which takes whatever the others leave */
        public uint64 size;
        public string fstype;

        public Part (Role role, uint64 size, string fstype) {
            this.role = role;
            this.size = size;
            this.fstype = fstype;
        }
    }

    public GenericArray<Part> parts = new GenericArray<Part> ();
    /* Where the new partitions go */
    public uint64 start;
    public uint64 length;

    public Proposal (uint64 start, uint64 length) {
        this.start = start;
        this.length = length;
        parts.add (new Part (EFI, EFI_SIZE, "vfat"));
        parts.add (new Part (BOOT, BOOT_SIZE, "ext4"));
        parts.add (new Part (ROOT, 0, "btrfs"));
    }

    /* A drive that is to be erased. GPT keeps a MiB at each end for itself. */
    public static Proposal whole_drive (uint64 size) {
        return new Proposal (MIB, size > 2 * MIB ? (size - 2 * MIB) / MIB * MIB : 0);
    }

    public uint64 size_of (Part part) {
        if (part.role != ROOT) {
            return part.size;
        }

        uint64 others = 0;
        for (uint i = 0; i < parts.length; i++) {
            if (parts[i].role != ROOT) {
                others += parts[i].size;
            }
        }

        return length > others ? (length - others) / MIB * MIB : 0;
    }

    public uint64 offset_of (uint index) {
        var offset = start;
        for (uint i = 0; i < index; i++) {
            offset += size_of (parts[i]);
        }

        return offset;
    }

    public void add_data (uint64 size) {
        parts.add (new Part (DATA, size, "ext4"));
    }

    /* Moves a partition one place towards the start */
    public void move_up (uint index) {
        if (index == 0 || index >= parts.length) {
            return;
        }

        var part = parts[index];
        parts.remove_index (index);
        parts.insert ((int) index - 1, part);
    }

    /* Why this cannot be created, or null */
    public unowned string? problem () {
        uint efi = 0, boot = 0, root = 0;
        for (uint i = 0; i < parts.length; i++) {
            unowned var part = parts[i];
            switch (part.role) {
                case EFI:
                    efi++;
                    if (part.size < 256 * MIB) {
                        return _("The EFI partition needs at least 256 MiB");
                    }

                    break;
                case BOOT:
                    boot++;
                    if (part.size < 512 * MIB) {
                        return _("The boot partition needs at least 512 MiB");
                    }

                    break;
                case ROOT:
                    root++;
                    if (size_of (part) < ROOT_MINIMUM) {
                        return _("The system partition needs at least 28 GiB");
                    }

                    break;
                default:
                    if (part.size < MIB) {
                        return _("A partition is empty");
                    }

                    break;
            }
        }

        return efi == 1 && boot == 1 && root == 1 ? null : _("The layout needs one EFI, boot and system partition");
    }

    public static unowned string partition_name (Role role) {
        switch (role) {
            case EFI: return EFI_NAME;
            case BOOT: return BOOT_NAME;
            case ROOT: return ROOT_NAME;
            default: return "";
        }
    }
}

/* Where Oculus Desktop can go on a drive that keeps what is on it */
public class Disks.Alongside : Object {
    public class Room : Object {
        /* The partition to make smaller, or null to use free space as it is */
        public Volume? shrink = null;
        /* The free space itself, or the free space after that partition */
        public uint64 free_start = 0;
        public uint64 free = 0;
        /* The smallest the partition can become */
        public uint64 smallest = 0;

        public uint64 maximum {
            get {
                if (shrink == null) {
                    return free;
                }

                return free + (shrink.size > smallest ? (shrink.size - smallest) / Proposal.MIB * Proposal.MIB : 0);
            }
        }

        /* The partition's new size for Oculus Desktop to get this much */
        public uint64 shrunk_size (uint64 wanted) {
            if (shrink == null || wanted <= free) {
                return shrink == null ? 0 : shrink.size;
            }

            return (shrink.size - (wanted - free)) / Proposal.MIB * Proposal.MIB;
        }

        public Proposal proposal (uint64 wanted) {
            var start = shrink == null || wanted <= free ? free_start : shrink.offset + shrunk_size (wanted);
            start = (start + Proposal.MIB - 1) / Proposal.MIB * Proposal.MIB;
            return new Proposal (start, wanted / Proposal.MIB * Proposal.MIB);
        }
    }

    /* Filesystems that can be made smaller with their files in place */
    public static bool can_shrink (string fstype) {
        return fstype == "ntfs" || fstype == "ext4" || fstype == "btrfs";
    }

    /* The room that wastes least of the other system for this much: free space if it will do */
    public static Room? best (GenericArray<Room> rooms, uint64 wanted) {
        Room? chosen = null;
        for (uint i = 0; i < rooms.length; i++) {
            var room = rooms[i];
            if (room.maximum < wanted) {
                continue;
            }

            var cost = wanted > room.free ? wanted - room.free : 0;
            if (chosen == null || cost < (wanted > chosen.free ? wanted - chosen.free : 0)) {
                chosen = room;
            }
        }

        return chosen;
    }
}
