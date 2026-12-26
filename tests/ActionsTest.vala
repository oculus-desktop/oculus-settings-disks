/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * What the page's buttons do, from the question asked to the calls made: against the computer of
 * fixtures/machine.gvariant served as UDisks on a private bus, with a stand-in for pkexec on PATH, so the helper's
 * arguments and secrets are seen and nothing reaches the real disks.
 */
using Disks;

const string UDISKS_ROOT = "/org/freedesktop/UDisks2";
const string BLOCKS = UDISKS_ROOT + "/block_devices/";

Variant managed;
string dir;
/* Where the fixture's mounted volume appears to be */
string games;
/* "Interface.Method object arguments" of every call that changes something */
GenericArray<string> calls;
/* Member to the D-Bus error it answers with */
HashTable<string, string> failing;
string home_record;
Mutex server_lock;

DBusMessage? serve (DBusConnection connection, owned DBusMessage message, bool incoming) {
    if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
        return message;
    }

    var member = message.get_member ();
    var path = message.get_path ();
    DBusMessage reply = new DBusMessage.method_reply (message);
    server_lock.lock ();
    if (member == "GetManagedObjects") {
        reply.set_body (new Variant.tuple ({ managed }));
    } else if (member == "CanFormat") {
        reply.set_body (new Variant ("((bs))", true, ""));
    } else if (member == "CanResize") {
        reply.set_body (new Variant ("((bts))", true, (uint64) 30, ""));
    } else if (member == "FindUserByName") {
        /* Granite asks who is signed in */
        reply.set_body (new Variant ("(s)", "/org/freedesktop/Accounts/User1000"));
    } else if (path.has_prefix ("/org/freedesktop/Accounts")) {
        reply = new DBusMessage.method_error_literal (message, "org.freedesktop.DBus.Error.UnknownMethod", member);
    } else if (member == "GetUserRecordByName") {
        reply.set_body (new Variant ("(sbo)", home_record, false, "/org/freedesktop/home1/home/sam"));
    } else if (member == "Get") {
        var fstab = new Variant.parsed ("('fstab', {'dir': <b'/var/mnt/Games'>})");
        reply.set_body (new Variant.tuple ({ new Variant.variant (new Variant.array (fstab.get_type (), { fstab })) }));
    } else {
        var body = message.get_body ();
        calls.add ("%s.%s %s %s".printf (
            message.get_interface ().replace ("org.freedesktop.UDisks2.", ""), member,
            path.replace (BLOCKS, "").replace (UDISKS_ROOT + "/drives/", ""), body != null ? body.print (false) : ""
        ));
        if (failing.contains (member)) {
            reply = new DBusMessage.method_error_literal (message, failing[member], "refused " + member);
        } else if (member == "Mount") {
            reply.set_body (new Variant ("(s)", "/run/media/sam/x"));
        } else if (member == "Unlock" || member == "CreatePartitionAndFormat") {
            reply.set_body (new Variant ("(o)", BLOCKS + "new"));
        } else if (member == "SmartGetAttributes" && path.has_suffix ("/data")) {
            reply.set_body (new Variant.parsed (
                "([(byte 5, 'reallocated-sector-count', uint16 0, 100, 90, 10, int64 8, 0, @a{sv} {})],)"
            ));
        } else if (member == "SmartGetAttributes") {
            reply.set_body (new Variant.parsed ("({'avail_spare': <byte 100>},)"));
        }
    }
    server_lock.unlock ();

    try {
        connection.send_message (reply, DBusSendMessageFlags.NONE, null);
    } catch (Error e) {
        warning ("%s", e.message);
    }

    return null;
}

/* The calls made since last asked */
string made () {
    server_lock.lock ();
    var text = string.joinv ("\n", calls.data);
    calls.remove_range (0, calls.length);
    server_lock.unlock ();
    return text;
}

/* What the helper was run with since last asked: "arguments <standard input" a line, newlines shown as | */
string helped () {
    var log = Path.build_filename (dir, "helper.log");
    string text = "";
    try {
        FileUtils.get_contents (log, out text);
    } catch (FileError e) {
        return "";
    }

    FileUtils.unlink (log);
    return text.strip ();
}

void put (string name, string contents) {
    try {
        FileUtils.set_contents (Path.build_filename (dir, name), contents);
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

delegate bool Condition ();

void wait_for (Condition condition) {
    var deadline = get_monotonic_time () + 10 * 1000000;
    while (!condition ()) {
        assert_true (get_monotonic_time () < deadline);
        MainContext.default ().iteration (false);
        Thread.usleep (2000);
    }
}

void collect (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> found) {
    if (widget.get_type ().is_a (type)) {
        found.add (widget);
    }

    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, found);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

T nth<T> (Gtk.Widget root, uint index) {
    var found = all (root, typeof (T));
    assert_true (index < found.length);
    return (T) found[index];
}

bool says (Gtk.Widget root, string part) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (var label in labels.data) {
        if (part in ((Gtk.Label) label).label) {
            return true;
        }
    }

    return false;
}

Gtk.Dialog? open_dialog () {
    var toplevels = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < toplevels.get_n_items (); i++) {
        var window = (Gtk.Window) toplevels.get_item (i);
        if (window is Gtk.Dialog && window.visible) {
            return (Gtk.Dialog) window;
        }
    }

    return null;
}

/* The next dialog, which must say @title */
Gtk.Dialog dialog (string title) {
    wait_for (() => open_dialog () != null);
    var found = open_dialog ();
    assert_true (says (found, title) || (found.title != null && title in found.title));
    return found;
}

void accept (Gtk.Dialog found) {
    assert_true (found.get_widget_for_response (Gtk.ResponseType.ACCEPT).sensitive);
    found.response (Gtk.ResponseType.ACCEPT);
}

bool acceptable (Gtk.Dialog found) {
    return found.get_widget_for_response (Gtk.ResponseType.ACCEPT).sensitive;
}

void cancel (Gtk.Dialog found) {
    found.response (Gtk.ResponseType.CANCEL);
}

void dismiss (string title) {
    dialog (title).response (Gtk.ResponseType.CLOSE);
}

/* Fixture: a page's worth of Actions, on the computer as it is now */
class Page {
    public Gtk.Window window;
    public UDisksClient client;
    public Actions actions;
    public int finished;

    public unowned Disks.Volume volume (string name) {
        unowned var found = client.snapshot.volumes[BLOCKS + name];
        assert_nonnull (found);
        return found;
    }

    public unowned Disks.Drive drive (string name) {
        unowned var found = client.snapshot.drive (UDISKS_ROOT + "/drives/" + name);
        assert_nonnull (found);
        return found;
    }

    public AsyncReadyCallback done () {
        finished = 0;
        return (obj, res) => finished++;
    }

    public void wait () {
        wait_for (() => finished == 1 && !actions.busy);
        var left = open_dialog ();
        if (left != null) {
            var labels = all (left, typeof (Gtk.Label));
            foreach (var label in labels.data) {
                printerr ("open: %s\n", ((Gtk.Label) label).label);
            }
        }
        assert_null (left);
    }
}

Page page;

delegate void Body ();

class Case {
    private Body body;

    public Case (owned Body body) {
        this.body = (owned) body;
    }

    public void set_up (void* fixture) {
        page = new Page () { window = new Gtk.Window (), client = new UDisksClient () };
        var label = new Gtk.Label ("");
        page.window.child = label;
        page.window.present ();
        var connected = false;
        page.client.connect_bus.begin ((obj, res) => {
            try {
                page.client.connect_bus.end (res);
            } catch (Error e) {
                error ("%s", e.message);
            }
            connected = true;
        });
        wait_for (() => connected);
        page.actions = new Actions (page.client, label);
        made ();
        helped ();
    }

    public void run (void* fixture) {
        body ();
    }

    public void tear_down (void* fixture) {
        /* GLib also calls this when it frees a case */
        if (page != null) {
            page.window.destroy ();
            page = null;
        }
        server_lock.lock ();
        failing.remove_all ();
        server_lock.unlock ();
    }
}

GenericArray<Case> cases;
unowned TestSuite suite;

void add (string name, owned Body body) {
    var added = new Case ((owned) body);
    cases.add (added);
    suite.add (new TestCase (name, added.set_up, added.run, added.tear_down));
}

void refuse (string member, string error_name = "org.freedesktop.UDisks2.Error.Failed") {
    server_lock.lock ();
    failing[member] = error_name;
    server_lock.unlock ();
}

void test_mounting () {
    page.actions.mount.begin (page.volume ("sdb"), page.done ());
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Filesystem.Mount sdb ({},)");

    refuse ("Mount");
    page.actions.mount.begin (page.volume ("sdb"), page.done ());
    var failed = dialog ("Could not mount the volume");
    assert_true (says (failed, "refused Mount"));
    dismiss ("Could not mount the volume");
    page.wait ();

    /* A password prompt the person closed is nothing to report */
    refuse ("Unmount", "org.freedesktop.UDisks2.Error.NotAuthorizedDismissed");
    page.actions.unmount.begin (page.volume ("sda1"), page.done ());
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Filesystem.Mount sdb ({},)\nFilesystem.Unmount sda1 ({},)");
}

void test_passphrases () {
    page.actions.unlock.begin (page.volume ("sda2"), page.done ());
    var asked = dialog ("Unlock /dev/sda2");
    assert_false (acceptable (asked));
    nth<Gtk.PasswordEntry> (asked, 0).text = "open sesame";
    accept (asked);
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Encrypted.Unlock sda2 ('open sesame', {})");

    page.actions.change_passphrase.begin (page.volume ("sda2"), page.done ());
    var current = dialog ("Current passphrase");
    nth<Gtk.PasswordEntry> (current, 0).text = "old";
    accept (current);
    wait_for (() => open_dialog () != null && says (open_dialog (), "New passphrase"));
    var next = dialog ("New passphrase");
    nth<Gtk.PasswordEntry> (next, 0).text = "new";
    nth<Gtk.PasswordEntry> (next, 1).text = "nwe";
    assert_false (acceptable (next));
    nth<Gtk.PasswordEntry> (next, 1).text = "new";
    accept (next);
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Encrypted.ChangePassphrase sda2 ('old', 'new', {})");

    page.actions.lock_volume.begin (page.volume ("sda2"), page.done ());
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Encrypted.Lock sda2 ({},)");

    page.actions.change_passphrase.begin (page.volume ("sda2"), page.done ());
    cancel (dialog ("Current passphrase"));
    wait_for (() => page.finished == 1);
    assert_cmpstr (made (), CompareOperator.EQ, "");
}

void test_rename_and_eject () {
    page.actions.rename.begin (page.volume ("sdb"), page.done ());
    var asked = dialog ("Rename volume");
    var name = nth<Gtk.Entry> (asked, 0);
    assert_cmpstr (name.text, CompareOperator.EQ, "PHOTOS");
    name.text = "TRIP";
    accept (asked);
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Filesystem.SetLabel sdb ('TRIP', {})");

    page.actions.eject.begin (page.drive ("stick"), page.done ());
    dismiss ("Safe to remove");
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Drive.Eject stick ({},)\nDrive.PowerOff stick ({},)");

    refuse ("PowerOff");
    page.actions.eject.begin (page.drive ("stick"), page.done ());
    dismiss ("Could not remove SanDisk Ultra");
    page.wait ();
}

void test_format () {
    put ("reply-opal-status", "{\"supported\": false, \"enabled\": false}");
    page.actions.format.begin (page.drive ("stick"), page.volume ("sdb"), page.done ());
    var asked = dialog ("Format /dev/sdb?");
    nth<Gtk.Entry> (asked, 0).text = "CARD";
    var encrypt = nth<Gtk.CheckButton> (asked, 0);
    encrypt.active = true;
    assert_false (acceptable (asked));
    nth<Gtk.PasswordEntry> (asked, 0).text = "hush";
    nth<Gtk.PasswordEntry> (asked, 1).text = "hush";
    accept (asked);
    page.wait ();
    var call = made ();
    assert_true (call.has_prefix ("Block.Format sdb ('exfat', {'label': <'CARD'>"));
    assert_true ("'encrypt.passphrase': <'hush'>" in call);
    assert_cmpstr (helped (), CompareOperator.EQ, "opal-status /dev/sdb <");

    /* A volume with startup entries is changed by the helper in one go */
    page.actions.format.begin (page.drive ("data"), page.volume ("sda1"), page.done ());
    asked = dialog ("Format /dev/sda1?");
    accept (asked);
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ,
                   "opal-status /dev/sda <\nformat /dev/sda1 btrfs  <|");
    assert_cmpstr (made (), CompareOperator.EQ, "");
}

void test_hardware_encryption () {
    put ("reply-opal-status", "{\"supported\": true, \"enabled\": false}");
    var state = -1;
    page.actions.opal_state.begin (page.drive ("data"), (obj, res) => state = page.actions.opal_state.end (res));
    wait_for (() => state != -1);
    assert_cmpint (state, CompareOperator.EQ, 1);
    assert_cmpstr (helped (), CompareOperator.EQ, "opal-status /dev/sda <");

    page.actions.format.begin (page.drive ("data"), page.volume ("sda2"), page.done ());
    var asked = dialog ("Format /dev/sda2?");
    /* Asked once per drive */
    assert_cmpstr (helped (), CompareOperator.EQ, "");
    nth<Gtk.CheckButton> (asked, 0).active = true;
    nth<Gtk.PasswordEntry> (asked, 0).text = "hush";
    nth<Gtk.PasswordEntry> (asked, 1).text = "hush";
    assert_false (acceptable (asked));
    nth<Gtk.PasswordEntry> (asked, 2).text = "boss";
    assert_true (acceptable (asked));
    var software = nth<Gtk.CheckButton> (asked, 1);
    software.active = true;
    assert_false (nth<Gtk.PasswordEntry> (asked, 2).visible);
    software.active = false;
    accept (asked);
    page.wait ();
    assert_true (helped ().has_prefix ("format-opal /dev/sda2 "));

    /* A drive that already encrypts itself, and one whose helper cannot say */
    put ("reply-opal-status", "{\"supported\": true, \"enabled\": true}");
    var locked = -1;
    page.actions.opal_state.begin (page.drive ("system"), (obj, res) => locked = page.actions.opal_state.end (res));
    wait_for (() => locked != -1);
    assert_cmpint (locked, CompareOperator.EQ, 2);
    put ("exit-opal-status", "1");
    var unknown = -1;
    page.actions.opal_state.begin (page.drive ("stick"), (obj, res) => unknown = page.actions.opal_state.end (res));
    wait_for (() => unknown != -1);
    assert_cmpint (unknown, CompareOperator.EQ, 0);
    FileUtils.unlink (dir + "/exit-opal-status");
}

void test_erase () {
    page.actions.erase_drive.begin (page.drive ("stick"), page.done ());
    var asked = dialog ("Erase SanDisk Ultra?");
    nth<Gtk.DropDown> (asked, 0).selected = 1;
    accept (asked);
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Block.Format sdb ('dos', {})");

    page.actions.erase_drive.begin (page.drive ("data"), page.done ());
    accept (dialog ("Erase WDC Blue?"));
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ, "erase /dev/sda gpt <");

    refuse ("Format");
    page.actions.erase_drive.begin (page.drive ("stick"), page.done ());
    accept (dialog ("Erase SanDisk Ultra?"));
    dismiss ("Could not erase the drive");
    page.wait ();
}

void test_delete () {
    page.actions.delete_partition.begin (page.drive ("data"), page.volume ("sda2"), page.done ());
    cancel (dialog ("Delete /dev/sda2?"));
    wait_for (() => page.finished == 1);
    assert_cmpstr (made (), CompareOperator.EQ, "");

    page.actions.delete_partition.begin (page.drive ("data"), page.volume ("sda2"), page.done ());
    accept (dialog ("Delete /dev/sda2?"));
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ, "Partition.Delete sda2 ({},)");

    page.actions.delete_partition.begin (page.drive ("data"), page.volume ("sda1"), page.done ());
    accept (dialog ("Delete /dev/sda1?"));
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ, "delete /dev/sda1 <");
}

void test_new_partition () {
    var segments = Layout.segments (page.drive ("data"));
    unowned var free = segments[segments.length - 1];
    assert_true (free.free);

    page.actions.add_partition.begin (page.drive ("data"), free, page.done ());
    var asked = dialog ("New partition");
    nth<Gtk.SpinButton> (asked, 0).value = 10;
    accept (asked);
    page.wait ();
    var call = made ();
    assert_true (call.has_prefix (
        "PartitionTable.CreatePartitionAndFormat sda (%s, 10000000000, '', ''".printf (free.offset.to_string ())
    ));

    /* Left at the most there is, it takes exactly the free space */
    refuse ("CreatePartitionAndFormat");
    page.actions.add_partition.begin (page.drive ("data"), free, page.done ());
    accept (dialog ("New partition"));
    dismiss ("Could not create the partition");
    page.wait ();
    assert_true ("(%s, %s, ".printf (free.offset.to_string (), free.size.to_string ()) in made ());
}

void test_default_layout () {
    page.actions.default_layout.begin (page.drive ("data"), page.done ());
    var asked = dialog ("Default layout for WDC Blue");
    var before = all (asked, typeof (Gtk.SpinButton)).length;
    var add = nth<Gtk.Button> (asked, 0);
    var buttons = all (asked, typeof (Gtk.Button));
    foreach (var button in buttons.data) {
        if (((Gtk.Button) button).label == "Add Partition") {
            add = (Gtk.Button) button;
        }
    }
    add.clicked ();
    assert_cmpint (all (asked, typeof (Gtk.SpinButton)).length, CompareOperator.EQ, (int) before + 1);
    nth<Gtk.SpinButton> (asked, before).value = 50;

    /* Too big a partition leaves no room for the system, and says so */
    nth<Gtk.SpinButton> (asked, before).value = 5000;
    assert_false (acceptable (asked));
    nth<Gtk.SpinButton> (asked, before).value = 50;
    assert_true (acceptable (asked));

    /* The added partition can move up, and go again */
    buttons = all (asked, typeof (Gtk.Button));
    Gtk.Button[] up = {}, remove = {};
    foreach (var button in buttons.data) {
        if (((Gtk.Button) button).tooltip_text == "Move up") {
            up += (Gtk.Button) button;
        } else if (((Gtk.Button) button).tooltip_text == "Remove") {
            remove += (Gtk.Button) button;
        }
    }
    assert_false (up[0].sensitive);
    var parts = up.length;
    up[parts - 1].clicked ();
    accept (asked);
    page.wait ();
    var lines = made ().split ("\n");
    assert_cmpint (lines.length, CompareOperator.EQ, parts + 1);
    assert_true (lines[0].has_prefix ("Block.Format sda ('gpt', {'tear-down': <true>})"));
    assert_true ("'EFI'" in lines[1]);
    assert_true ("'oculus-root'" in string.joinv ("\n", lines));

    refuse ("CreatePartitionAndFormat");
    page.actions.default_layout.begin (page.drive ("data"), page.done ());
    accept (dialog ("Default layout for WDC Blue"));
    wait_for (() => open_dialog () != null && says (open_dialog (), "Could not create the layout"));
    dismiss ("Could not create the layout");
    page.wait ();
}

void test_install_alongside () {
    page.actions.install_alongside.begin (page.drive ("data"), page.done ());
    wait_for (() => open_dialog () != null && says (open_dialog (), "Install alongside on WDC Blue"));
    var asked = dialog ("Install alongside on WDC Blue");
    assert_true (says (asked, "cannot be made smaller here"));
    assert_true (says (asked, "Free space is used."));
    made ();
    accept (asked);
    page.wait ();
    var lines = made ().split ("\n");
    assert_cmpint (lines.length, CompareOperator.GE, 2);
    foreach (var line in lines) {
        assert_true (line.has_prefix ("PartitionTable.CreatePartitionAndFormat sda "));
    }

    page.actions.install_alongside.begin (page.drive ("stick"), page.done ());
    dismiss ("Not enough room on SanDisk Ultra");
    wait_for (() => page.finished == 1);
}

void test_resize () {
    page.actions.resize.begin (page.drive ("data"), page.volume ("sda1"), page.done ());
    wait_for (() => open_dialog () != null);
    var asked = dialog ("Resize or move /dev/sda1");
    made ();
    nth<Gtk.SpinButton> (asked, 0).value = 600;
    accept (asked);
    page.wait ();
    var call = made ();
    /* 600 GB, in whole MiB */
    assert_true ("Partition.Resize sda1 (599999381504," in call);
    assert_true ("Filesystem.Resize sda1 (" in call);

    /* Nothing changed, nothing done */
    page.actions.resize.begin (page.drive ("data"), page.volume ("sda1"), page.done ());
    wait_for (() => open_dialog () != null);
    made ();
    accept (dialog ("Resize or move /dev/sda1"));
    wait_for (() => page.finished == 1);
    assert_cmpstr (made (), CompareOperator.EQ, "");

    /* Moving asks a second time */
    page.actions.resize.begin (page.drive ("data"), page.volume ("sda1"), page.done ());
    wait_for (() => open_dialog () != null);
    asked = dialog ("Resize or move /dev/sda1");
    nth<Gtk.SpinButton> (asked, 0).value = 500;
    nth<Gtk.SpinButton> (asked, 1).value = 5;
    made ();
    accept (asked);
    wait_for (() => open_dialog () != null && says (open_dialog (), "Move /dev/sda1?"));
    accept (dialog ("Move /dev/sda1?"));
    page.wait ();
    assert_true (helped ().has_prefix ("move /dev/sda1 "));
}

void test_games_and_startup () {
    page.actions.set_games_drive.begin (page.volume ("sdb"), true, page.done ());
    dismiss ("Game launchers can use this volume");
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ, "games-drive /dev/sdb on <");
    assert_cmpstr (made (), CompareOperator.EQ, "Filesystem.Mount sdb ({},)");

    put ("exit-games-drive", "1");
    page.actions.set_games_drive.begin (page.volume ("sdb"), false, page.done ());
    dismiss ("Could not stop game launchers using the volume");
    page.wait ();
    /* 126 is a password prompt that was closed */
    put ("exit-games-drive", "126");
    page.actions.set_games_drive.begin (page.volume ("sdb"), true, page.done ());
    page.wait ();
    FileUtils.unlink (dir + "/exit-games-drive");
    helped ();

    page.actions.set_startup_mount.begin (page.volume ("sdb"), true, page.done ());
    page.wait ();
    var call = made ();
    assert_true (call.has_prefix ("Block.AddConfigurationItem sdb (('fstab', {"));
    assert_true ("b'/var/mnt/PHOTOS'" in call);
    page.actions.set_startup_mount.begin (page.volume ("sda1"), false, page.done ());
    page.wait ();
    assert_true (made ().has_prefix ("Block.RemoveConfigurationItem sda1 (('fstab', {"));
}

void test_encryption () {
    page.actions.set_tpm_unlock.begin (page.volume ("sda2"), true, page.done ());
    var asked = dialog ("Unlock at startup with the security chip?");
    nth<Gtk.PasswordEntry> (asked, 0).text = "pass";
    accept (asked);
    page.wait ();
    page.actions.set_tpm_unlock.begin (page.volume ("sda2"), false, page.done ());
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ, "tpm-enroll /dev/sda2 <pass|\ntpm-remove /dev/sda2 <");

    page.actions.encrypt.begin (page.volume ("sda1"), page.done ());
    asked = dialog ("Encrypt /dev/sda1?");
    assert_true (says (asked, "no longer be mounted at startup"));
    nth<Gtk.PasswordEntry> (asked, 0).text = "pass";
    nth<Gtk.PasswordEntry> (asked, 1).text = "pass";
    accept (asked);
    page.wait ();
    page.actions.resume_encryption.begin (page.volume ("sda1"), page.done ());
    asked = dialog ("Resume encrypting /dev/sda1");
    nth<Gtk.PasswordEntry> (asked, 0).text = "pass";
    accept (asked);
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ, "encrypt /dev/sda1 <pass|\nresume /dev/sda1 <pass|");

    page.actions.encrypt_system.begin (page.volume ("nvme0n1p3"), page.done ());
    accept (dialog ("Encrypt this computer?"));
    dismiss ("Restart to encrypt");
    wait_for (() => page.finished == 1);
    assert_cmpstr (helped (), CompareOperator.EQ, "schedule-os-encrypt /dev/nvme0n1p3 <");

    put ("exit-schedule-os-encrypt", "1");
    page.actions.encrypt_system.begin (page.volume ("nvme0n1p3"), page.done ());
    accept (dialog ("Encrypt this computer?"));
    var failed = dialog ("Could not set up encryption");
    assert_true (says (failed, "refused schedule-os-encrypt"));
    dismiss ("Could not set up encryption");
    page.wait ();
    FileUtils.unlink (dir + "/exit-schedule-os-encrypt");
    assert_cmpstr (helped (), CompareOperator.EQ, "schedule-os-encrypt /dev/nvme0n1p3 <");

    page.actions.factory_reset.begin (page.drive ("data"), page.done ());
    asked = dialog ("Factory reset WDC Blue?");
    assert_false (acceptable (asked));
    nth<Gtk.Entry> (asked, 0).text = " PSID123 ";
    accept (asked);
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ, "factory-reset /dev/sda <PSID123|");
}

void test_recovery_key () {
    put ("reply-recovery-status", "{\"letters\": false, \"words\": true}");
    page.actions.replace_recovery_key.begin (page.volume ("sda2"), page.done ());
    var told = dialog ("Nothing to replace");
    assert_true (says (told, "already made of words"));
    cancel (told);
    page.wait ();

    put ("reply-recovery-status", "{\"letters\": true}");
    put ("reply-recovery-add",
         "{\"words\": [\"apple\", \"bread\", \"cloud\", \"dune\", \"ember\"], \"confirm\": [2, 5]}");
    helped ();
    page.actions.replace_recovery_key.begin (page.volume ("sda2"), page.done ());
    var key = dialog ("Your new recovery key");
    assert_true (says (key, "5. ember"));
    assert_false (acceptable (key));
    nth<Gtk.Entry> (key, 0).text = "bread";
    assert_false (acceptable (key));
    nth<Gtk.Entry> (key, 1).text = " ember ";
    accept (key);
    page.wait ();
    assert_cmpstr (helped (), CompareOperator.EQ,
                   "recovery status /dev/sda2 <\nrecovery add /dev/sda2 <|\nrecovery commit /dev/sda2 <bread ember|");

    /* Where the security chip does not open the volume, the key in use is asked for */
    put ("exit-recovery-add", "1");
    page.actions.replace_recovery_key.begin (page.volume ("sda2"), page.done ());
    var current = dialog ("Current recovery key of /dev/sda2");
    nth<Gtk.Entry> (current, 0).text = "OLD-KEY";
    accept (current);
    dismiss ("Could not replace the recovery key");
    page.wait ();
    assert_true ("recovery add /dev/sda2 <OLD-KEY|" in helped ());
    FileUtils.unlink (dir + "/exit-recovery-add");
}

void test_health () {
    page.actions.selftest.begin (page.drive ("data"), true, page.done ());
    page.wait ();
    page.actions.abort_selftest.begin (page.drive ("system"), page.done ());
    page.wait ();
    assert_cmpstr (made (), CompareOperator.EQ,
                   "Drive.Ata.SmartSelftestStart data ('extended', {})\nNVMe.Controller.SmartSelftestAbort system ({},)");

    page.actions.health_details.begin (page.drive ("data"), page.done ());
    var shown = dialog ("WDC Blue");
    assert_true (says (shown, "reallocated sector count"));
    assert_true (says (shown, "100 (worst 90, threshold 10)"));
    shown.response (Gtk.ResponseType.CLOSE);
    page.actions.health_details.begin (page.drive ("system"), page.done ());
    shown = dialog ("Samsung SSD 990 PRO");
    assert_true (says (shown, "avail spare"));
    shown.response (Gtk.ResponseType.CLOSE);

    refuse ("SmartGetAttributes");
    page.actions.health_details.begin (page.drive ("data"), page.done ());
    dismiss ("Could not read the drive’s health");
}

void test_home () {
    var image = Path.build_filename (dir, "sam.home");
    home_record = """{"status": {"abc": {"fileSystemType": "btrfs", "diskSize": 53687091200, "diskFloor": 10737418240}},
                      "binding": {"abc": {"imagePath": "%s"}}}""".printf (image);
    Home? home = null;
    Home.load.begin ((obj, res) => home = Home.load.end (res));
    wait_for (() => home != null);
    assert_true (home.size == 53687091200);
    assert_true (home.floor == 10737418240);
    assert_true (home.range.minimum <= home.range.maximum);

    var finished = false;
    page.actions.resize_home.begin (home, () => finished = true);
    var asked = dialog ("Home folder size");
    made ();
    accept (asked);
    wait_for (() => finished && !page.actions.busy);
    assert_true (made ().has_prefix ("org.freedesktop.home1.Manager.ResizeHome /org/freedesktop/home1 ('"));

    /* Only a Btrfs image in a .home file can change size while in use */
    foreach (var record in new string[] {
        "{}",
        """{"status": {"abc": {"fileSystemType": "ext4"}}, "binding": {"abc": {}}}""",
        """{"status": {"abc": {"fileSystemType": "btrfs"}}, "binding": {"abc": {"imagePath": "/dev/sdz"}}}""",
        """{"status": {"abc": {"fileSystemType": "btrfs"}}, "binding": {"abc": {"imagePath": "/x/sam.home"}}}""",
        "not json"
    }) {
        home_record = record;
        var loaded = false;
        Home.load.begin ((obj, res) => {
            assert_null (Home.load.end (res));
            loaded = true;
        });
        wait_for (() => loaded);
    }
}

/* Stopped after the cases, and never released */
TestDBus bus_daemon;

int main (string[] args) {
    unowned string[] program = args[0:1];
    var fixtures = args[1];
    Test.init (ref program);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }

    /* The bus starts before GTK, as GTestDBus's watcher must not inherit its drivers; it clears the display */
    var display = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    bus_daemon = new TestDBus (TestDBusFlags.NONE);
    bus_daemon.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    if (wayland != null) {
        Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
    }
    var address = bus_daemon.get_bus_address ();
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", address, true);
    Environment.set_variable ("OCULUS_DISKS_LIVE", "0", true);
    if (!Gtk.init_check ()) {
        return 77;
    }

    DBusConnection server;
    try {
        dir = DirUtils.make_tmp ("disks-actions-XXXXXX");
        /* pkexec, as far as the page knows it: notes what it was asked to run and answers from files */
        put ("pkexec", """#!/bin/sh
shift
name=$1
[ "$1" = recovery ] && name=recovery-$2
input=$(tr '\n' '|')
echo "$* <$input" >> "%s/helper.log"
if [ -f "%s/exit-$name" ]; then
    echo "refused $name" >&2
    exit "$(cat "%s/exit-$name")"
fi
if [ -f "%s/reply-$name" ]; then cat "%s/reply-$name"; else echo '{}'; fi
""".replace ("%s", dir));
        FileUtils.chmod (dir + "/pkexec", 0755);
        Environment.set_variable ("PATH", dir + ":" + Environment.get_variable ("PATH"), true);

        string text;
        FileUtils.get_contents (Path.build_filename (fixtures, "machine.gvariant"), out text);
        /* Where volumes are mounted has to be there to be measured */
        /* A tmpfs, so that how full this computer's disk is does not decide how small the volume can get */
        games = DirUtils.mkdtemp ("/dev/shm/disks-games-XXXXXX");
        assert_nonnull (games);
        text = text.replace ("b'/var/mnt/Games'", "b'%s'".printf (games));
        managed = Variant.parse (new VariantType ("a{oa{sa{sv}}}"), text);
        calls = new GenericArray<string> ();
        failing = new HashTable<string, string> (str_hash, str_equal);
        server = new DBusConnection.for_address_sync (address,
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        server.add_filter (serve);
        foreach (var name in new string[] { "org.freedesktop.UDisks2", "org.freedesktop.home1", "org.freedesktop.Accounts" }) {
            server.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                              new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
        }
    } catch (Error e) {
        error ("%s", e.message);
    }

    cases = new GenericArray<Case> ();
    var created = new TestSuite ("actions");
    suite = created;
    TestSuite.get_root ().add_suite ((owned) created);
    add ("mounting", test_mounting);
    add ("passphrases", test_passphrases);
    add ("rename-and-eject", test_rename_and_eject);
    add ("format", test_format);
    add ("hardware-encryption", test_hardware_encryption);
    add ("erase", test_erase);
    add ("delete", test_delete);
    add ("new-partition", test_new_partition);
    add ("default-layout", test_default_layout);
    add ("install-alongside", test_install_alongside);
    add ("resize", test_resize);
    add ("games-and-startup", test_games_and_startup);
    add ("encryption", test_encryption);
    add ("recovery-key", test_recovery_key);
    add ("health", test_health);
    add ("home", test_home);
    var status = Test.run ();
    bus_daemon.stop ();

    DirUtils.remove (games);
    try {
        var left = Dir.open (dir);
        for (unowned var name = left.read_name (); name != null; name = left.read_name ()) {
            FileUtils.unlink (Path.build_filename (dir, name));
        }
    } catch (FileError e) {
        warning ("%s", e.message);
    }
    DirUtils.remove (dir);
    return status;
}
