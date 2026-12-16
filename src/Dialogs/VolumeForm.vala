/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Filesystem, name and encryption, for formatting a volume or making a partition */
public class Disks.VolumeForm : Object {
    private string[] types = {};
    private Gtk.DropDown type_dropdown;
    private Gtk.Entry name_entry;
    private Gtk.CheckButton encrypt_check;
    private Gtk.PasswordEntry passphrase_entry;
    private Gtk.PasswordEntry confirm_entry;
    private Gtk.CheckButton software_check;
    private Gtk.PasswordEntry admin_entry;
    private FormDialog dialog;
    private bool hardware_possible;

    public string fstype {
        get { return types[type_dropdown.selected]; }
    }

    public string label {
        get { return name_entry.text; }
    }

    public string? passphrase {
        get { return encrypt_check.active ? passphrase_entry.text : null; }
    }

    /* Encrypt with the drive itself, which is the default wherever it can */
    public bool hardware {
        get { return encrypt_check.active && hardware_possible && !software_check.active; }
    }

    public string admin_password {
        get { return admin_entry.text; }
    }

    public VolumeForm (FormDialog dialog, UDisksClient client, Drive drive, bool hardware_possible) {
        this.dialog = dialog;
        this.hardware_possible = hardware_possible;

        string[] titles = {};
        var preferred = Filesystems.default_for (drive);
        var selected = 0;
        foreach (unowned var type in Filesystems.CHOICES) {
            if (client.can_format (type)) {
                if (type == preferred) {
                    selected = types.length;
                }

                types += type;
                titles += Filesystems.title (type);
            }
        }

        type_dropdown = new Gtk.DropDown.from_strings (titles) { selected = selected };
        name_entry = new Gtk.Entry () { max_length = (int) Filesystems.label_limit (types[selected]) };
        encrypt_check = new Gtk.CheckButton.with_label (_("Encrypt with a passphrase"));
        passphrase_entry = new Gtk.PasswordEntry () { placeholder_text = _("Passphrase"), show_peek_icon = true };
        confirm_entry = new Gtk.PasswordEntry () { placeholder_text = _("Confirm passphrase") };
        software_check = new Gtk.CheckButton.with_label (_("Use software encryption instead"));
        admin_entry = new Gtk.PasswordEntry () { placeholder_text = _("New drive admin password"), show_peek_icon = true };

        var hardware_note = new Gtk.Label (_(
            "This drive encrypts by itself, which costs no speed but relies on the drive’s firmware. " +
            "Save the admin password: it is needed to remove this volume later."
        )) { wrap = true, xalign = 0, max_width_chars = 40 };
        hardware_note.add_css_class (Granite.CssClass.DIM);

        var secrets = new Gtk.Box (VERTICAL, 6);
        secrets.append (passphrase_entry);
        secrets.append (confirm_entry);
        if (hardware_possible) {
            secrets.append (hardware_note);
            secrets.append (admin_entry);
            secrets.append (software_check);
        }

        var revealer = new Gtk.Revealer () { child = secrets };

        dialog.add_field (_("Format"), type_dropdown);
        dialog.add_field (_("Name"), name_entry);
        dialog.add_widget (encrypt_check);
        dialog.add_widget (revealer);

        type_dropdown.notify["selected"].connect (() => {
            name_entry.max_length = (int) Filesystems.label_limit (fstype);
        });
        encrypt_check.toggled.connect (() => {
            revealer.reveal_child = encrypt_check.active;
            validate ();
        });
        software_check.toggled.connect (() => {
            admin_entry.visible = hardware_note.visible = !software_check.active;
            validate ();
        });
        passphrase_entry.changed.connect (validate);
        confirm_entry.changed.connect (validate);
        admin_entry.changed.connect (validate);
        validate ();
    }

    private void validate () {
        dialog.can_accept = !encrypt_check.active || (
            passphrase_entry.text != "" && passphrase_entry.text == confirm_entry.text
            && (!hardware || admin_entry.text != "")
        );
    }
}
