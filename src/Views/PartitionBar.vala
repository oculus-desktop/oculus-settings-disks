/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The drive as a strip: one block per partition or gap, roughly to scale */
public class Disks.PartitionBar : Gtk.Box {
    /* How wide the whole strip would like to be */
    public int natural_width = 2000;

    construct {
        orientation = HORIZONTAL;
        spacing = 2;
        height_request = 32;
        add_css_class ("partition-bar");
    }

    public void update (GenericArray<Layout.Segment> segments, Protection protection, uint64 total) {
        while (get_first_child () != null) {
            remove (get_first_child ());
        }

        for (uint i = 0; i < segments.length; i++) {
            var segment = segments[i];
            var block = new Segment (total > 0 ? (double) segment.size / total : 1, natural_width) {
                tooltip_text = "%s · %s".printf (
                    segment.free ? _("Free space") : DrivePage.volume_title (segment.volume),
                    format_size (segment.size)
                )
            };
            if (segment.free) {
                block.add_css_class ("free");
            } else if (protection.volume_reason (segment.volume) != null) {
                block.add_css_class ("system");
            } else {
                block.add_css_class ("data");
            }

            append (block);
        }
    }

    private class Segment : Gtk.Widget {
        public double fraction { get; construct; }

        public int scale { get; construct; }

        public Segment (double fraction, int scale) {
            Object (fraction: fraction, scale: scale);
        }

        construct {
            add_css_class ("segment");
            hexpand = true;
            overflow = HIDDEN;
        }

        /* A small partition stays visible; a large one takes its share of the rest */
        public override void measure (
            Gtk.Orientation orientation, int for_size,
            out int minimum, out int natural, out int minimum_baseline, out int natural_baseline
        ) {
            minimum_baseline = natural_baseline = -1;
            if (orientation == HORIZONTAL) {
                minimum = 6;
                natural = 6 + (int) (fraction * scale);
            } else {
                minimum = natural = 32;
            }
        }
    }
}
