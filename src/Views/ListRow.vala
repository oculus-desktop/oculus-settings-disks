/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* A row of a card: an optional icon, a title with a small description under it, and controls at the end */
public class Disks.ListRow : Gtk.ListBoxRow {
    private Gtk.Box box;

    public ListRow (string title, string subtitle = "", string? icon_name = null) {
        box = new Gtk.Box (HORIZONTAL, 6);

        if (icon_name != null) {
            box.append (new Gtk.Image.from_icon_name (icon_name) { icon_size = LARGE });
        }

        var labels = new Gtk.Box (VERTICAL, 0) { hexpand = true, valign = CENTER };
        labels.append (new Gtk.Label (title) { xalign = 0, ellipsize = END });
        if (subtitle != "") {
            var description = new Gtk.Label (subtitle) { xalign = 0, wrap = true };
            description.add_css_class (Granite.CssClass.DIM);
            description.add_css_class (Granite.CssClass.SMALL);
            labels.append (description);
        }

        box.append (labels);
        child = box;
        activatable = false;
    }

    public void add_suffix (Gtk.Widget widget) {
        widget.valign = CENTER;
        box.append (widget);
    }

    /* A card of rows under a header, as on the other settings pages */
    public static Gtk.ListBox section (Gtk.Box parent, string title, string description = "") {
        var list = new Gtk.ListBox () { selection_mode = NONE, overflow = HIDDEN };
        list.add_css_class (Granite.STYLE_CLASS_RICH_LIST);
        list.add_css_class (Granite.STYLE_CLASS_CARD);
        list.add_css_class (Granite.STYLE_CLASS_ROUNDED);

        var header = new Granite.HeaderLabel (title) { mnemonic_widget = list };
        if (description != "") {
            header.secondary_text = description;
        }

        var group = new Gtk.Box (VERTICAL, 6);
        group.append (header);
        group.append (list);
        parent.append (group);
        return list;
    }
}
