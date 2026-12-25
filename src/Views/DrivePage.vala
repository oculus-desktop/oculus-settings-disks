/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* One drive: its layout, volumes and health */
public class Disks.DrivePage : Switchboard.SettingsPage {
    public string drive_path { get; construct; }
    public UDisksClient client { get; construct; }

    private Actions actions;
    private Gtk.Box content;
    private PartitionBar bar;
    private Gtk.Box sections;
    private Gtk.Button eject_button;
    private Gtk.Button erase_button;
    private Gtk.Button? layout_button = null;
    private Gtk.Button? alongside_button = null;
    private Home? home = null;
    /* Homes that are folders on the system volume, measured by the helper: the user's own, then everyone's */
    private int64 home_bytes = -1;
    private int64 home_uncompressed = -1;
    private bool other_homes = false;
    private bool measuring = false;
    private bool measuring_all = false;
    private Json.Array? all_homes = null;
    private int opal_state = 0;
    private uint progress_source = 0;

    public DrivePage (UDisksClient client, Drive drive) {
        Object (
            client: client,
            drive_path: drive.path,
            header: drive.is_loop ? _("Disk Images") : (drive.is_external ? _("Removable") : _("Internal")),
            title: drive.name,
            description: drive.is_loop
                ? _("View and change the partitions in this disk image.")
                : _("View and change the partitions on this drive."),
            icon: new ThemedIcon (drive.icon_name),
            show_end_title_buttons: true
        );
    }

    construct {
        actions = new Actions (client, this);
        bar = new PartitionBar ();
        sections = new Gtk.Box (VERTICAL, 24);
        content = new Gtk.Box (VERTICAL, 24);
        content.append (bar);
        content.append (sections);
        var spinner = new Gtk.Spinner () { spinning = true };
        var working_label = new Gtk.Label ("") { wrap = true, xalign = 0 };
        var working_box = new Gtk.Box (HORIZONTAL, 12) { halign = CENTER, visible = false };
        working_box.append (spinner);
        working_box.append (working_label);
        var page = new Gtk.Box (VERTICAL, 24);
        page.append (working_box);
        page.append (content);
        child = page;
        actions.notify["working"].connect (() => {
            working_label.label = actions.working;
            working_box.visible = actions.working != "";
            if (actions.working != "") {
                announce (actions.working, Gtk.AccessibleAnnouncementPriority.MEDIUM);
            }
        });

        eject_button = add_start_button (_("Eject"));
        erase_button = add_button (_("Erase Drive…"));
        /* Only where Oculus Desktop is being installed */
        if (Live.active ()) {
            layout_button = add_button (_("Use Default Layout…"));
            alongside_button = add_button (_("Install Alongside…"));
            layout_button.clicked.connect (() => {
                unowned var drive = client.snapshot.drive (drive_path);
                if (drive != null) {
                    actions.default_layout.begin (drive);
                }
            });
            alongside_button.clicked.connect (() => {
                unowned var drive = client.snapshot.drive (drive_path);
                if (drive != null) {
                    actions.install_alongside.begin (drive);
                }
            });
        }

        eject_button.clicked.connect (() => {
            unowned var drive = client.snapshot.drive (drive_path);
            if (drive != null) {
                actions.eject.begin (drive);
            }
        });
        erase_button.clicked.connect (() => {
            unowned var drive = client.snapshot.drive (drive_path);
            if (drive != null) {
                actions.erase_drive.begin (drive);
            }
        });
        actions.notify["busy"].connect (() => {
            content.sensitive = !actions.busy;
            eject_button.sensitive = !actions.busy;
        });

        map.connect (() => load_extras.begin ());
        update ();
    }

    /* Things that take a moment to find out, fetched when the page is first looked at */
    private async void load_extras () {
        unowned var drive = client.snapshot.drive (drive_path);
        if (drive == null) {
            return;
        }

        if (client.protection.drive_reason (drive) != null && !drive.is_loop) {
            home = yield Home.load ();
            /* Not waited for: a large home takes a while, and the rest of the page need not */
            measure_home.begin ();
        }

        /* Looked up again: the drives are replaced whenever anything changes, which it may have during the waits */
        drive = client.snapshot.drive (drive_path);
        if (drive == null) {
            return;
        }

        if (!drive.is_external) {
            opal_state = yield actions.opal_state (drive);
        }

        update ();
    }

    public static string volume_title (Volume volume) {
        var content = volume.content ();
        if (content.label != "") {
            return content.label;
        }

        if (content.swap_active || content.fstype == "swap") {
            return _("Swap");
        }

        if (content.mounted) {
            return content.mount_points[0];
        }

        if (volume.locked) {
            return _("Encrypted volume");
        }

        return content.fstype == "" ? _("Unformatted volume") : _("%s volume").printf (Filesystems.title (content.fstype));
    }

    public void update () {
        unowned var drive = client.snapshot.drive (drive_path);
        if (drive == null) {
            return;
        }

        title = drive.name;
        status = drive.media_available ? format_size (drive.size) : _("No card");
        var reason = client.protection.drive_reason (drive);
        var segments = Layout.segments (drive);
        bar.update (segments, client.protection, drive.size);
        bar.visible = segments.length > 0;

        eject_button.visible = drive.is_external && reason == null && (drive.ejectable || drive.can_power_off);
        erase_button.visible = drive.media_available && !drive.is_loop;
        erase_button.sensitive = reason == null && drive.block != null && !drive.block.read_only;
        erase_button.tooltip_text = reason;

        if (layout_button != null) {
            layout_button.visible = erase_button.visible;
            layout_button.sensitive = erase_button.sensitive;
            /* MBR disks are left alone: Oculus Desktop needs a GPT one */
            alongside_button.visible = drive.table_type == "gpt" && drive.partitions.length > 0;
            alongside_button.sensitive = erase_button.sensitive;
        }

        while (sections.get_first_child () != null) {
            sections.remove (sections.get_first_child ());
        }

        if (!drive.media_available) {
            sections.append (new Gtk.Label (_("Insert a card to see what is on it")));
            return;
        }

        var volumes = ListRow.section (
            sections, _("Volumes"),
            segments.length == 0 ? _("Nothing on this drive yet. Erase it to create partitions.") : ""
        );
        for (uint i = 0; i < segments.length; i++) {
            var segment = segments[i];
            volumes.append (segment.free ? free_row (drive, segment) : volume_row (drive, segment.volume));
        }

        if ((home != null || home_bytes >= 0 || measuring) && reason != null && !Live.active ()) {
            add_home_section ();
        }

        if (!drive.is_loop) {
            add_health_section (drive);
        }
    }

    private Gtk.Widget free_row (Drive drive, Layout.Segment segment) {
        var row = new ListRow (_("Free space"), format_size (segment.size));
        var button = new Gtk.Button.with_label (_("New Partition…"));
        button.sensitive = drive.block != null && !drive.block.read_only;
        button.clicked.connect (() => actions.add_partition.begin (drive, segment));
        row.add_suffix (button);
        return row;
    }

    private delegate void Activated ();

    private static void menu_item (Menu menu, SimpleActionGroup group, string label, owned Activated activated) {
        var name = "item%d".printf (menu.get_n_items ());
        var action = new SimpleAction (name, null);
        action.activate.connect (() => activated ());
        group.add_action (action);
        menu.append (label, "volume." + name);
    }

    private Gtk.Widget volume_row (Drive drive, Volume volume) {
        var item = volume.content ();
        var reason = client.protection.volume_reason (volume);

        string[] details = { format_size (volume.size) };
        if (volume.encrypted) {
            details += volume.locked ? _("Encrypted, locked") : _("Encrypted");
        }

        if (item.fstype != "" && item.fstype != "crypto_LUKS") {
            details += Filesystems.title (item.fstype);
        }

        if (item.mounted) {
            details += _("Mounted at %s").printf (item.mount_points[0]);
        }

        if (volume.read_only) {
            details += _("Read-only");
        }

        var row = new ListRow (volume_title (volume), string.joinv (" · ", details));

        if (reason != null) {
            row.add_suffix (new Gtk.Image.from_icon_name ("changes-prevent-symbolic") {
                tooltip_text = reason
            });
        }

        if (Helper.encryption_pending (volume.uuid)) {
            add_encryption_progress (row, volume);
        }

        if (volume.locked) {
            var unlock = new Gtk.Button.with_label (_("Unlock…"));
            unlock.clicked.connect (() => actions.unlock.begin (volume));
            row.add_suffix (unlock);
        } else if (item.has_filesystem && reason == null) {
            var mount = new Gtk.Button.with_label (item.mounted ? _("Unmount") : _("Mount"));
            mount.clicked.connect (() => {
                if (item.mounted) {
                    actions.unmount.begin (volume);
                } else {
                    actions.mount.begin (volume);
                }
            });
            row.add_suffix (mount);
        }

        var menu = new Menu ();
        var group = new SimpleActionGroup ();
        var writable = !volume.read_only && !volume.is_container;

        if (item.has_filesystem && writable && reason == null) {
            menu_item (menu, group, _("Rename…"), () => actions.rename.begin (volume));
        }

        Filesystems.ResizeMethod shrink, grow;
        actions.resize_methods (volume, out shrink, out grow);
        /* A volume the drive encrypts itself keeps the size it was made with */
        var fixed_size = volume.encrypted && opal_state == 2;
        var movable = actions.can_move (drive, volume);
        if (!fixed_size && (movable || shrink != NOT_SUPPORTED || grow != NOT_SUPPORTED)) {
            menu_item (menu, group, movable ? _("Resize or Move…") : _("Resize…"), () => actions.resize.begin (drive, volume));
        }

        if (volume.encrypted && volume.cleartext != null && reason == null) {
            menu_item (menu, group, _("Lock"), () => actions.lock_volume.begin (volume));
        }

        if (volume.encrypted) {
            menu_item (menu, group, _("Change Passphrase…"), () => actions.change_passphrase.begin (volume));
        }

        var encryptable = !volume.encrypted && writable && reason == null && !volume.swap_active
            && item.fstype in new string[] { "btrfs", "ext4", "xfs", "exfat", "vfat", "ntfs" };
        if (encryptable) {
            menu_item (menu, group, _("Encrypt…"), () => actions.encrypt.begin (volume));
        }

        var system_volume = !volume.encrypted && "/sysroot" in item.mount_points
            && item.fstype in new string[] { "btrfs", "ext4" };
        if (system_volume && !Live.active ()) {
            menu_item (menu, group, _("Encrypt…"), () => actions.encrypt_system.begin (volume));
        }

        if (writable && reason == null) {
            menu_item (menu, group, _("Format…"), () => actions.format.begin (drive, volume));
        }

        if (writable && reason == null && volume.is_partition) {
            menu_item (menu, group, _("Delete…"), () => actions.delete_partition.begin (drive, volume));
        }

        /* Exchanging a recovery key of letters for one of words */
        if (volume.encrypted && volume.version == "2" && !drive.is_external && !drive.is_loop && !Live.active ()) {
            menu_item (menu, group, _("Replace Recovery Key…"), () => actions.replace_recovery_key.begin (volume));
        }

        /* At startup: not for drives that come and go */
        var startup = !drive.is_external && !drive.is_loop && reason == null && !Live.active ();
        var tpm = volume.encrypted && volume.version == "2" && Helper.has_tpm () && !drive.is_external && !drive.is_loop && !Live.active ();
        if (tpm) {
            var on = volume.has_crypttab;
            var label = on ? _("Don’t Unlock at Startup") : _("Unlock at Startup…");
            if (reason != null) {
                /* Whether the system volume is enrolled is only known to root */
                menu_item (menu, group, _("Unlock at Startup…"), () => actions.set_tpm_unlock.begin (volume, true));
                menu_item (menu, group, _("Ask for the Passphrase at Startup"), () => actions.set_tpm_unlock.begin (volume, false));
            } else {
                menu_item (menu, group, label, () => actions.set_tpm_unlock.begin (volume, !on));
            }
        }

        if (startup && item.has_filesystem && item.uuid != "" && (!volume.encrypted || volume.has_crypttab)) {
            var on = item.has_fstab;
            menu_item (menu, group, on ? _("Don’t Mount at Startup") : _("Mount at Startup"), () => actions.set_startup_mount.begin (volume, !on));
        }

        /* For game launchers (docs/adr/0025): anywhere it is mounted, and fine for other uses too */
        if (item.has_filesystem && item.uuid != "" && reason == null && !Live.active () && !volume.swap_active
            && (!volume.encrypted || volume.cleartext != null) && item.fstype != "swap") {
            var on = item.is_games_drive;
            menu_item (menu, group, on ? _("Don’t Use For Games") : _("Use For Games"), () => actions.set_games_drive.begin (volume, !on));
        }

        if (menu.get_n_items () > 0) {
            row.insert_action_group ("volume", group);
            row.add_suffix (new Gtk.MenuButton () {
                icon_name = "open-menu",
                menu_model = menu,
                has_frame = false,
                tooltip_text = _("Volume actions")
            });
        }

        return row;
    }

    private void add_encryption_progress (ListRow row, Volume volume) {
        var fraction = Helper.encryption_progress (volume.uuid);
        if (fraction >= 0) {
            row.add_suffix (new Gtk.ProgressBar () {
                fraction = fraction,
                show_text = true,
                tooltip_text = _("Encrypting")
            });
            if (progress_source == 0) {
                progress_source = Timeout.add_seconds (2, () => {
                    progress_source = 0;
                    update ();
                    return Source.REMOVE;
                });
            }
        } else {
            var resume = new Gtk.Button.with_label (_("Resume Encrypting…"));
            resume.clicked.connect (() => actions.resume_encryption.begin (volume));
            row.add_suffix (resume);
        }
    }

    private async void measure_home () {
        if (measuring) {
            return;
        }

        measuring = true;
        update ();
        try {
            var reply = yield Helper.run ({ "own-home-size" });
            other_homes = reply.get_boolean_member ("others");
            /* An image's size is already known from homed */
            home_bytes = home != null || reply.get_null_member ("size") ? -1 : reply.get_int_member ("size");
            home_uncompressed = member_or (reply, "uncompressed", -1);
        } catch (Error e) {
            debug ("No home folder size: %s", e.message);
        }

        measuring = false;
        update ();
    }

    private static int64 member_or (Json.Object object, string name, int64 otherwise) {
        return !object.has_member (name) || object.get_null_member (name) ? otherwise : object.get_int_member (name);
    }

    /* Both sizes, where the helper could tell them apart: an image's compression is inside its encryption */
    private static string sizes (int64 on_disk, int64 uncompressed) {
        return uncompressed < 0 ? format_size (on_disk)
            : _("%s on disk · %s uncompressed").printf (format_size (on_disk), format_size (uncompressed));
    }

    private void add_home_section () {
        var list = ListRow.section (sections, all_homes == null ? _("Home Folder") : _("Home Folders"));
        if (all_homes == null) {
            var size = home != null ? format_size (home.size)
                : home_bytes < 0 ? _("Calculating…") : sizes (home_bytes, home_uncompressed);
            var row = new ListRow (_("Size"), size, "user-home");
            if (home != null) {
                row.add_suffix (change_size_button ());
            } else if (home_bytes < 0) {
                /* A large home takes a while: shown to be working, not broken */
                row.add_suffix (new Gtk.Spinner () { spinning = true });
            }

            list.append (row);
            if (other_homes) {
                list.append (all_users_row ());
            }

            return;
        }

        all_homes.foreach_element ((array, index, node) => {
            var entry = node.get_object ();
            var own = entry.get_string_member ("user") == Environment.get_user_name ();
            var size = own && home != null ? format_size (home.size)
                : sizes (entry.get_int_member ("size"), member_or (entry, "uncompressed", -1));
            var row = new ListRow (entry.get_string_member ("name"), size, "user-home");
            if (own && home != null) {
                row.add_suffix (change_size_button ());
            }

            list.append (row);
        });
    }

    private Gtk.Button change_size_button () {
        var button = new Gtk.Button.with_label (_("Change Size…"));
        button.clicked.connect (() => {
            actions.resize_home.begin (home, () => load_extras.begin ());
        });
        return button;
    }

    private Gtk.Widget all_users_row () {
        var row = new ListRow (_("Other users"), _("An administrator can see the size of their home folders"),
                               "system-users");
        /* The page may be rebuilt while the helper works, so this is drawn from what is known, not from the click */
        var button = new Gtk.Button.with_label (measuring_all ? _("Calculating…") : _("Show All…"));
        button.sensitive = !measuring_all;
        button.clicked.connect (() => show_all_homes.begin ());
        if (measuring_all) {
            row.add_suffix (new Gtk.Spinner () { spinning = true });
        }

        row.add_suffix (button);
        return row;
    }

    private async void show_all_homes () {
        measuring_all = true;
        update ();
        try {
            var reply = yield Helper.run ({ "home-sizes" });
            all_homes = reply.get_array_member ("homes");
        } catch (IOError.CANCELLED e) {
            /* The password prompt was closed */
        } catch (Error e) {
            warning ("Could not measure the home folders: %s", e.message);
        }

        measuring_all = false;
        update ();
    }

    private void add_health_section (Drive drive) {
        var list = ListRow.section (sections, _("Health"));
        var health = drive.health;

        if (opal_state > 0) {
            var row = new ListRow (_("Self-encryption"), opal_state == 2 ? _("In use") : _("Supported"));
            if (opal_state == 2 && client.protection.drive_reason (drive) == null) {
                var reset = new Gtk.Button.with_label (_("Factory Reset…"));
                reset.clicked.connect (() => actions.factory_reset.begin (drive));
                row.add_suffix (reset);
            }

            list.append (row);
        }

        if (health.state == UNAVAILABLE) {
            list.append (new ListRow (_("Health information is not available")));
            return;
        }

        string[] details = {};
        if (health.temperature_kelvin > 0) {
            details += _("%.0f °C").printf (health.temperature_kelvin - 273.15);
        }

        if (health.power_on_seconds > 0) {
            details += _("%s hours powered on").printf ((health.power_on_seconds / 3600).to_string ());
        }

        unowned string title;
        unowned string icon_name;
        switch (health.state) {
            case FAILING:
                title = _("Failing: back up your files now");
                icon_name = "dialog-error";
                break;
            case WARNING:
                title = _("Showing signs of wear: keep a backup");
                icon_name = "dialog-warning";
                break;
            default:
                title = _("Healthy");
                icon_name = "security-high";
                break;
        }

        var summary = new ListRow (title, string.joinv (" · ", details), icon_name);
        var details_button = new Gtk.Button.with_label (_("Details…"));
        details_button.clicked.connect (() => actions.health_details.begin (drive));
        summary.add_suffix (details_button);
        list.append (summary);

        var test = new ListRow (_("Self-test"), selftest_text (health));
        if (health.testing) {
            var cancel = new Gtk.Button.with_label (_("Cancel"));
            cancel.clicked.connect (() => actions.abort_selftest.begin (drive));
            test.add_suffix (cancel);
        } else {
            var quick = new Gtk.Button.with_label (_("Short Test"));
            quick.clicked.connect (() => actions.selftest.begin (drive, false));
            var extended = new Gtk.Button.with_label (_("Extended Test"));
            extended.clicked.connect (() => actions.selftest.begin (drive, true));
            test.add_suffix (quick);
            test.add_suffix (extended);
        }

        list.append (test);
    }

    private static string selftest_text (Health health) {
        switch (health.selftest_status) {
            case "inprogress":
                return _("Running, %d%% left").printf (health.selftest_percent_remaining);
            case "success":
                return _("The last test passed");
            case "aborted":
            case "interrupted":
            case "ctrl_reset":
            case "ns_removed":
            case "aborted_format":
            case "aborted_sanitize":
                return _("The last test did not finish");
            case "":
                return _("No test has been run");
            default:
                return _("The last test failed");
        }
    }
}
