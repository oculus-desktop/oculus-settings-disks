/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The partitions of a drive and the free space between them, in disk order */
namespace Disks.Layout {
    public const uint64 MIB = 1024 * 1024;

    public class Segment : Object {
        public Volume? volume = null;
        public uint64 offset = 0;
        public uint64 size = 0;
        /* Free space inside an MBR extended partition */
        public bool in_extended = false;

        public bool free {
            get { return volume == null; }
        }
    }

    private static void add_free (GenericArray<Segment> segments, uint64 start, uint64 end, bool in_extended) {
        var aligned_start = (start + MIB - 1) / MIB * MIB;
        var aligned_end = end / MIB * MIB;
        if (aligned_end > aligned_start && aligned_end - aligned_start >= MIB) {
            var segment = new Segment ();
            segment.offset = aligned_start;
            segment.size = aligned_end - aligned_start;
            segment.in_extended = in_extended;
            segments.add (segment);
        }
    }

    private static void fill (GenericArray<Segment> segments, Drive drive, uint64 start, uint64 end, bool inside) {
        var position = start;
        for (uint i = 0; i < drive.partitions.length; i++) {
            var partition = drive.partitions[i];
            if (partition.is_contained != inside) {
                continue;
            }

            add_free (segments, position, partition.offset, inside);
            if (partition.is_container) {
                /* Each logical partition needs a little room before it for its own table */
                fill (segments, drive, partition.offset + MIB, partition.offset + partition.size, true);
            } else {
                var segment = new Segment ();
                segment.volume = partition;
                segment.offset = partition.offset;
                segment.size = partition.size;
                segments.add (segment);
            }

            position = partition.offset + partition.size;
        }

        add_free (segments, position, end, inside);
    }

    public static GenericArray<Segment> segments (Drive drive) {
        var segments = new GenericArray<Segment> ();
        if (drive.table_type == "") {
            var volumes = drive.volumes ();
            if (volumes.length > 0) {
                var segment = new Segment ();
                segment.volume = volumes[0];
                segment.size = volumes[0].size;
                segments.add (segment);
            }

            return segments;
        }

        /* GPT keeps a second copy of its table in the last sectors */
        var end = drive.table_type == "gpt" && drive.size > MIB ? drive.size - MIB : drive.size;
        fill (segments, drive, MIB, end, false);
        return segments;
    }

    /* How large a partition can become: up to the next partition or the end of the usable space */
    public static uint64 maximum_size (Drive drive, Volume volume) {
        if (!volume.is_partition) {
            return volume.size;
        }

        var list = segments (drive);
        for (uint i = 0; i < list.length; i++) {
            if (list[i].volume != volume) {
                continue;
            }

            if (i + 1 < list.length && list[i + 1].free && list[i + 1].in_extended == volume.is_contained) {
                return list[i + 1].offset + list[i + 1].size - volume.offset;
            }
        }

        return volume.size;
    }
}
