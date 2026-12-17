/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The sidebar of drives and the page of the chosen one */
public class Disks.DisksView : Gtk.Box {
    private UDisksClient client = new UDisksClient ();
    private Gtk.Stack stack;
    private string listed = "";
    private bool live = Live.active ();
    /* What was already open when the page came up, or null until that is known */
    private HashTable<string, bool>? open_before = null;
    private bool visible_now = false;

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

    private static bool is_open (Volume volume) {
        return volume.mounted || (volume.encrypted && volume.cleartext != null);
    }

    private void remember_open () {
        var open = new HashTable<string, bool> (str_hash, str_equal);
        client.snapshot.volumes.foreach ((path, volume) => {
            if (is_open (volume)) {
                open[path] = true;
            }
        });
        open_before = open;
    }

    public void shown () {
        visible_now = true;
        /* Before the drives have been read, the first update records it */
        if (client.snapshot.drives.length > 0) {
            remember_open ();
        }
    }

    /*
     * On the installation medium, this page is where the installer goes to set up drives. It needs them
     * free again afterwards, so what was opened here is unmounted and locked.
     */
    public async void hidden () {
        visible_now = false;
        var before = open_before;
        open_before = null;
        if (!live || before == null) {
            return;
        }

        var opened = new GenericArray<Volume> ();
        var protection = new Protection (client.snapshot);
        client.snapshot.volumes.foreach ((path, volume) => {
            if (is_open (volume) && !before.contains (path) && protection.volume_reason (volume) == null) {
                opened.add (volume);
            }
        });

        /* Unlocked volumes last, as what is inside them has to be unmounted first */
        opened.sort_with_data ((a, b) => (int) a.encrypted - (int) b.encrypted);
        for (uint i = 0; i < opened.length; i++) {
            var volume = opened[i];
            try {
                if (volume.mounted) {
                    yield client.unmount (volume);
                }

                if (volume.encrypted && volume.cleartext != null) {
                    yield client.lock (volume);
                }
            } catch (Error e) {
                warning ("Unable to close %s: %s", volume.device, e.message);
            }
        }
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

    /*
     * Homes have their own section on the system drive, and discs belong to Files. On the installation
     * medium, a disk image is the live system itself.
     */
    private bool hidden_drive (Drive drive) {
        return drive.optical
            || (drive.is_loop && (live || drive.block.loop_backing_file.has_suffix (".home")));
    }

    private void update () {
        if (visible_now && open_before == null && client.snapshot.drives.length > 0) {
            remember_open ();
        }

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
