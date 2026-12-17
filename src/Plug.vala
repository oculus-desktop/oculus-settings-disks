/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Disks.Plug : Switchboard.Plug {
    private DisksView? view = null;

    public Plug () {
        GLib.Intl.bindtextdomain (GETTEXT_PACKAGE, LOCALEDIR);
        GLib.Intl.bind_textdomain_codeset (GETTEXT_PACKAGE, "UTF-8");

        var settings = new Gee.TreeMap<string, string?> (null, null);
        settings.set ("hardware/disks", null);

        Object (
            category: Category.HARDWARE,
            code_name: "com.oculusdesktop.settings.disks",
            display_name: _("Disks"),
            description: _("Manage drives and partitions, and check drive health"),
            icon: "drive-harddisk",
            supported_settings: settings
        );
    }

    public override Gtk.Widget get_widget () {
        if (view == null) {
            view = new DisksView ();
        }

        return view;
    }

    public override void shown () {
        if (view != null) {
            view.shown ();
        }
    }

    public override void hidden () {
        if (view != null) {
            view.hidden.begin ();
        }
    }

    public override void search_callback (string location) {
    }

    public override async Gee.TreeMap<string, string> search (string search) {
        var results = new Gee.TreeMap<string, string> (
            (GLib.CompareDataFunc<string>)strcmp,
            (Gee.EqualDataFunc<string>)str_equal
        );
        foreach (unowned var topic in new string[] {
            _("Partitions"), _("Format a drive"), _("Eject"), _("Drive health"), _("Encryption"), _("Home folder size")
        }) {
            results.set ("%s → %s".printf (display_name, topic), "");
        }

        return results;
    }
}

public Switchboard.Plug get_plug (Module module) {
    debug ("Activating Disks plug");

    return new Disks.Plug ();
}
