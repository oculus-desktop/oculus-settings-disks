/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The sizes a homed LUKS home can be given */
namespace Disks.HomeSize {
    public struct Range {
        public uint64 minimum;
        public uint64 maximum;
    }

    /*
     * size and floor come from homed; available and total are of the OS volume, which holds the image. The maximum
     * leaves the reserve that oculus-home-space would otherwise take back.
     */
    public static Range range (uint64 size, uint64 floor, uint64 available, uint64 total) {
        const uint64 GIB = Filesystems.GIB;
        var minimum = (floor + uint64.max (16 * GIB, floor / 10) + GIB - 1) / GIB * GIB;
        var reserve = Filesystems.update_reserve (total);
        var maximum = size;
        if (available > reserve) {
            maximum = size + (available - reserve);
        }

        maximum = maximum / GIB * GIB;
        return { uint64.min (minimum, size), uint64.max (maximum, size) };
    }
}
