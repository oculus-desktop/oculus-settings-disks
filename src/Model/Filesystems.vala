/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The filesystems a volume can be formatted as, and how each one can be resized */
namespace Disks.Filesystems {
    public const uint64 GIB = 1024 * 1024 * 1024;

    public const string[] CHOICES = { "btrfs", "ext4", "exfat", "ntfs", "vfat", "swap", "efi" };

    /* "efi" is not a filesystem of its own: FAT32 in a partition of the type that firmware looks for */
    public const string EFI_PARTITION_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";
    public const string SWAP_PARTITION_TYPE = "0657fd6d-a4ab-43c4-84e5-0933c84b4f4f";

    /* libblockdev's resize flags, which UDisks.Manager.CanResize returns */
    public const uint64 OFFLINE_SHRINK = 1 << 1;
    public const uint64 OFFLINE_GROW = 1 << 2;
    public const uint64 ONLINE_SHRINK = 1 << 3;
    public const uint64 ONLINE_GROW = 1 << 4;

    public static unowned string title (string fstype) {
        switch (fstype) {
            case "btrfs": return "Btrfs";
            case "ext4": return "ext4";
            case "ext3": return "ext3";
            case "ext2": return "ext2";
            case "xfs": return "XFS";
            case "exfat": return "exFAT";
            case "ntfs": return "NTFS";
            case "vfat": return "FAT32";
            case "swap": return _("Swap");
            case "efi": return _("EFI system partition");
            case "crypto_LUKS": return _("Encrypted");
            case "BitLocker": return "BitLocker";
            default: return fstype;
        }
    }

    public static unowned string default_for (Drive drive) {
        return drive.is_external ? "exfat" : "btrfs";
    }

    public static uint label_limit (string fstype) {
        switch (fstype) {
            case "efi":
            case "vfat": return 11;
            case "exfat": return 15;
            case "swap": return 15;
            case "ext4": return 16;
            case "ntfs": return 128;
            default: return 255;
        }
    }

    /* Filesystems that record a Unix owner, which would otherwise be root */
    public static bool has_owners (string fstype) {
        return fstype == "btrfs" || fstype == "ext4";
    }

    public enum ResizeMethod {
        NOT_SUPPORTED,
        /* While mounted */
        ONLINE,
        /* Mount it first: Btrfs resizes no other way */
        ONLINE_AFTER_MOUNT,
        /* While not mounted */
        OFFLINE,
        OFFLINE_AFTER_UNMOUNT
    }

    public static ResizeMethod resize_method (uint64 flags, bool mounted, bool shrinking, bool protected_volume) {
        var online = (flags & (shrinking ? ONLINE_SHRINK : ONLINE_GROW)) != 0;
        var offline = (flags & (shrinking ? OFFLINE_SHRINK : OFFLINE_GROW)) != 0;

        if (mounted) {
            if (online) {
                return ONLINE;
            }

            return offline && !protected_volume ? ResizeMethod.OFFLINE_AFTER_UNMOUNT : ResizeMethod.NOT_SUPPORTED;
        }

        if (offline) {
            return OFFLINE;
        }

        return online ? ResizeMethod.ONLINE_AFTER_MOUNT : ResizeMethod.NOT_SUPPORTED;
    }

    /* Room kept free on the volume that OS updates are written to; the same as oculus-home-space restores */
    public static uint64 update_reserve (uint64 total) {
        return uint64.max (48 * GIB, total / 10);
    }

    /* The smallest size worth offering for a shrink */
    public static uint64 minimum_size (uint64 used, uint64 total, bool system) {
        var margin = system ? update_reserve (total) : uint64.max (256 * 1024 * 1024, used / 20);
        return uint64.min (total, used + margin);
    }
}
