/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * The page in a window of its own, for trying it against a fake UDisks. Not installed.
 * With a directory as argument it saves a picture of each drive's page there and quits.
 */
int main (string[] args) {
    Disks.Helper.disabled = true;
    Disks.Helper.replies = new HashTable<string, string> (str_hash, str_equal);
    Disks.Helper.replies["own-home-size"] = "{\"size\": 214000000000, \"uncompressed\": 310500000000, \"others\": true}";
    var directory = args.length > 1 ? args[1] : null;
    var app = new Gtk.Application ("com.oculusdesktop.disks.preview", NON_UNIQUE);
    app.startup.connect (() => {
        Granite.init ();

        /* Look as it does on Oculus Desktop, wherever this is built */
        var settings = Gtk.Settings.get_default ();
        settings.gtk_theme_name = "io.elementary.stylesheet.blueberry";
        settings.gtk_icon_theme_name = "elementary";
        settings.gtk_font_name = "Inter 9";
        settings.gtk_interface_color_scheme = Environment.get_variable ("DISKS_PREVIEW_DARK") != null
            ? Gtk.InterfaceColorScheme.DARK : Gtk.InterfaceColorScheme.LIGHT;

        /* The parts of System Settings' own stylesheet that lay out a page's header */
        var provider = new Gtk.CssProvider ();
        provider.load_from_string ("""
            settingspage .header-area header { margin: 0; }
            settingspage .header-area image.large-icons { -gtk-icon-size: 48px; margin: 0 1px 0 -4px; }
            settingspage .header-area, settingspage .content-area { padding: 1rem; }
        """);
        Gtk.StyleContext.add_provider_for_display (
            Gdk.Display.get_default (), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        );
    });
    app.activate.connect (() => {
        var view = new Disks.DisksView ();
        var window = new Gtk.ApplicationWindow (app) {
            default_width = 900,
            default_height = 760,
            child = view,
            titlebar = new Gtk.Grid () { visible = false }
        };
        window.present ();

        if (directory != null) {
            var shot = 0;
            Timeout.add (1500, () => {
                if (shot > 0) {
                    save (window, Path.build_filename (directory, "drive%d.png".printf (shot)));
                }

                if (!view.show_drive (shot++)) {
                    app.quit ();
                    return Source.REMOVE;
                }

                return Source.CONTINUE;
            });
        }
    });
    return app.run ({ args[0] });
}

void save (Gtk.Window window, string path) {
    var paintable = new Gtk.WidgetPaintable (window);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.free_to_node ();
    if (node != null) {
        window.get_native ().get_renderer ().render_texture (node, null).save_to_png (path);
    }
}
