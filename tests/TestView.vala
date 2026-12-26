/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * The page itself, against the computer of fixtures/machine.gvariant served as UDisks on a private bus that
 * stands in for the system bus. The polkit helper is turned off, so nothing reaches the real disks.
 */
using Disks;

const string UDISKS_ROOT = "/org/freedesktop/UDisks2";
const string BLOCK_PATHS = UDISKS_ROOT + "/block_devices/";

Variant managed;
/* "Interface.Method object-path" of every call but the ones that only read */
GenericArray<string> calls;
Mutex calls_lock;

DBusMessage? serve (DBusConnection connection, owned DBusMessage message, bool incoming) {
    if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
        return message;
    }

    var reply = new DBusMessage.method_reply (message);
    var member = message.get_member ();
    if (member == "GetManagedObjects") {
        reply.set_body (new Variant.tuple ({ managed }));
    } else if (member == "CanFormat") {
        reply.set_body (new Variant ("((bs))", true, ""));
    } else if (member == "CanResize") {
        reply.set_body (new Variant ("((bts))", true, (uint64) 24, ""));
    } else {
        calls_lock.lock ();
        calls.add ("%s.%s %s".printf (message.get_interface ().replace ("org.freedesktop.UDisks2.", ""), member,
                                      message.get_path ()));
        calls_lock.unlock ();
        if (member == "Mount") {
            reply.set_body (new Variant ("(s)", "/run/media/sam/x"));
        }
    }

    try {
        connection.send_message (reply, DBusSendMessageFlags.NONE, null);
    } catch (Error e) {
        warning ("%s", e.message);
    }

    return null;
}

void settle (uint milliseconds) {
    var loop = new MainLoop ();
    Timeout.add (milliseconds, () => {
        loop.quit ();
        return Source.REMOVE;
    });
    loop.run ();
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

bool says (Gtk.Widget root, string text) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (var label in labels.data) {
        if (((Gtk.Label) label).label == text) {
            return true;
        }
    }

    return false;
}

Gtk.Button? button (Gtk.Widget root, string text) {
    var buttons = all (root, typeof (Gtk.Button));
    foreach (var widget in buttons.data) {
        if (((Gtk.Button) widget).label == text) {
            return (Gtk.Button) widget;
        }
    }

    return null;
}

Gtk.Stack stack_of (DisksView view) {
    var stacks = all (view, typeof (Gtk.Stack));
    return (Gtk.Stack) stacks[0];
}

DrivePage page (DisksView view, string drive) {
    var child = stack_of (view).get_child_by_name (UDISKS_ROOT + "/drives/" + drive);
    assert_nonnull (child);
    return (DrivePage) child;
}

DisksView open_view (Gtk.Window window) {
    var view = new DisksView ();
    window.child = view;
    window.present ();
    for (var i = 0; i < 100 && stack_of (view).get_first_child () == null; i++) {
        settle (50);
    }

    return view;
}

/* The page of the case that is running, in a window of its own */
Gtk.Window window;
DisksView view;

void set_up (void* fixture) {
    window = new Gtk.Window ();
    view = open_view (window);
    calls_lock.lock ();
    calls.remove_range (0, calls.length);
    calls_lock.unlock ();
}

void tear_down (void* fixture) {
    window.destroy ();
    window = null;
    view = null;
}

void test_drives () {

    /* The home's disk image belongs to the system drive, so it has no page of its own */
    assert_nonnull (stack_of (view).get_child_by_name (UDISKS_ROOT + "/drives/system"));
    assert_cmpint (all (stack_of (view), typeof (DrivePage)).length, CompareOperator.EQ, 4);

    var system = page (view, "system");
    assert_cmpstr (system.title, CompareOperator.EQ, "Samsung SSD 990 PRO");
    assert_true (says (system, "oculus-root"));
    /* The running system's drive cannot be erased, and its volume cannot be unmounted */
    var erase = button (system, "Erase Drive…");
    assert_nonnull (erase);
    assert_false (erase.sensitive);
    assert_nonnull (erase.tooltip_text);
    assert_null (button (system, "Unmount"));

    var data = page (view, "data");
    assert_true (button (data, "Erase Drive…").sensitive);
    assert_true (says (data, "Games"));
    assert_true (says (data, "Free space"));
    assert_nonnull (button (data, "Unlock…"));

    assert_true (says (page (view, "reader"), "Insert a card to see what is on it"));

    assert_true (view.show_drive (2));
    assert_false (view.show_drive (9));
}

void test_mount_and_unmount () {
    button (page (view, "stick"), "Mount").clicked ();
    settle (300);
    button (page (view, "data"), "Unmount").clicked ();
    settle (300);

    calls_lock.lock ();
    var made = string.joinv (",", calls.data);
    calls_lock.unlock ();
    assert_cmpstr (made, CompareOperator.EQ, "Filesystem.Mount %ssdb,Filesystem.Unmount %ssda1".printf (BLOCK_PATHS, BLOCK_PATHS));
}

/* Never released, only stopped once the tests are over */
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
    if (!Gtk.init_check ()) {
        return 77;
    }

    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", address, true);
    Environment.set_variable ("OCULUS_DISKS_LIVE", "0", true);
    Helper.disabled = true;
    calls = new GenericArray<string> ();

    DBusConnection server;
    try {
        string text;
        FileUtils.get_contents (Path.build_filename (fixtures, "machine.gvariant"), out text);
        managed = Variant.parse (new VariantType ("a{oa{sa{sv}}}"), text);
        server = new DBusConnection.for_address_sync (address,
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        server.add_filter (serve);
        server.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                          new Variant ("(su)", "org.freedesktop.UDisks2", 0), null, DBusCallFlags.NONE, -1);
    } catch (Error e) {
        error ("%s", e.message);
    }

    var suite = new TestSuite ("view");
    suite.add (new TestCase ("drives", set_up, (fixture) => test_drives (), tear_down));
    suite.add (new TestCase ("mount", set_up, (fixture) => test_mount_and_unmount (), tear_down));
    TestSuite.get_root ().add_suite ((owned) suite);
    var status = Test.run ();
    bus_daemon.stop ();
    return status;
}
