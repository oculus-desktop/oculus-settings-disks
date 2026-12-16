/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The sidebar of drives and the page of the chosen one */
public class Disks.DisksView : Gtk.Box {
    private UDisksClient client = new UDisksClient ();
    private Gtk.Stack stack;
    private string listed = "";

    construct {
        stack = new Gtk.Stack () { hexpand = true };
        var sidebar = new Switchboard.SettingsSidebar (stack) { show_title_buttons = true };

        var paned = new Gtk.Paned (HORIZONTAL) {
            start_child = sidebar,
            end_child = stack,
            position = 220,
            resize_start_child = false,
            shrink_start_child = false,
            shrink_end_child = false,
            hexpand = true
        };
        append (paned);

        var provider = new Gtk.CssProvider ();
        provider.load_from_string ("""
            .partition-bar .segment { border-radius: 4px; background-color: @accent_color; }
            .partition-bar .segment.system { background-color: alpha(currentColor, 0.45); }
            .partition-bar .segment.free { background-color: alpha(currentColor, 0.12); }
        """);
        Gtk.StyleContext.add_provider_for_display (
            Gdk.Display.get_default (), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        );

        client.changed.connect (update);
        client.connect_bus.begin ((obj, res) => {
            try {
                client.connect_bus.end (res);
            } catch (Error e) {
                warning ("Unable to reach UDisks: %s", e.message);
            }
        });
    }

    public bool show_drive (int index) {
        var child = stack.get_first_child ();
        for (var i = 0; i < index && child != null; i++) {
            child = child.get_next_sibling ();
        }

        if (child != null) {
            stack.visible_child = child;
        }

        return child != null;
    }

    /* Homes have their own section on the system drive, and discs belong to Files */
    private static bool hidden_drive (Drive drive) {
        return drive.optical || (drive.is_loop && drive.block.loop_backing_file.has_suffix (".home"));
    }

    private void update () {
        var paths = new StringBuilder ();
        var drives = client.snapshot.drives;
        for (uint i = 0; i < drives.length; i++) {
            if (!hidden_drive (drives[i])) {
                paths.append (drives[i].path + "\n");
            }
        }

        /* Rebuilt only when a drive comes or goes, which keeps the groups in order */
        if (paths.str != listed) {
            listed = paths.str;
            var selected = stack.visible_child_name;
            while (stack.get_first_child () != null) {
                stack.remove (stack.get_first_child ());
            }

            for (uint i = 0; i < drives.length; i++) {
                if (!hidden_drive (drives[i])) {
                    stack.add_named (new DrivePage (client, drives[i]), drives[i].path);
                }
            }

            if (selected != null && stack.get_child_by_name (selected) != null) {
                stack.visible_child_name = selected;
            }

            return;
        }

        for (var child = stack.get_first_child (); child != null; child = child.get_next_sibling ()) {
            ((DrivePage) child).update ();
        }
    }
}
