/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* A question with a few fields and one button that acts. ask () is true when that button was pressed. */
public class Disks.FormDialog : Granite.MessageDialog {
    private Gtk.Button accept_button;
    private Gtk.Widget? first_field = null;

    public FormDialog (
        Gtk.Window? parent, string title, string description, string icon_name,
        string accept_label, bool destructive
    ) {
        Object (
            primary_text: title,
            secondary_text: description,
            image_icon: new ThemedIcon (icon_name),
            buttons: Gtk.ButtonsType.CANCEL,
            transient_for: parent,
            modal: true
        );

        accept_button = (Gtk.Button) add_button (accept_label, Gtk.ResponseType.ACCEPT);
        accept_button.add_css_class (destructive ? "destructive-action" : "suggested-action");
        custom_bin.orientation = VERTICAL;
        custom_bin.spacing = 6;
    }

    public void add_widget (Gtk.Widget widget) {
        custom_bin.append (widget);
    }

    public void add_field (string label, Gtk.Widget widget) {
        custom_bin.append (new Granite.HeaderLabel (label) { mnemonic_widget = widget });
        custom_bin.append (widget);
        if (first_field == null) {
            first_field = widget;
        }
    }

    public bool can_accept {
        set { accept_button.sensitive = value; }
    }

    public async bool ask () {
        var accepted = false;
        ulong handler = 0;
        handler = response.connect ((id) => {
            accepted = id == Gtk.ResponseType.ACCEPT;
            disconnect (handler);
            destroy ();
            Idle.add (ask.callback);
        });
        present ();
        /* Otherwise the title, being selectable, takes the focus and shows up selected */
        if (first_field == null || !first_field.grab_focus ()) {
            get_widget_for_response (Gtk.ResponseType.CANCEL).grab_focus ();
        }

        yield;
        return accepted;
    }
}
