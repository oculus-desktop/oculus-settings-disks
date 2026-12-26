/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using Disks;

const uint64 GIB = 1024 * 1024 * 1024;
const string BLOCKS = "/org/freedesktop/UDisks2/block_devices/";
const string DRIVES = "/org/freedesktop/UDisks2/drives/";

string fixtures;

Snapshot load () {
    try {
        string text;
        FileUtils.get_contents (Path.build_filename (fixtures, "machine.gvariant"), out text);
        return Parser.parse (Variant.parse (new VariantType ("a{oa{sa{sv}}}"), text));
    } catch (Error e) {
        error ("%s", e.message);
    }
}

/* The fixture computer, parsed afresh for each case that looks at it */
Snapshot snapshot;

void set_up (void* fixture) {
    snapshot = load ();
}

void tear_down (void* fixture) {
    snapshot = null;
}

void test_parser () {
    assert_cmpuint (snapshot.drives.length, CompareOperator.EQ, 5);

    unowned var system = snapshot.drive (DRIVES + "system");
    assert_cmpuint (system.partitions.length, CompareOperator.EQ, 3);
    assert_cmpstr (system.table_type, CompareOperator.EQ, "gpt");
    assert_cmpint (system.health.state, CompareOperator.EQ, HealthState.GOOD);
    assert_cmpuint ((uint) system.health.power_on_seconds, CompareOperator.EQ, 2150 * 3600);

    unowned var data = snapshot.drive (DRIVES + "data");
    assert_cmpint (data.health.state, CompareOperator.EQ, HealthState.WARNING);
    assert_true (data.health.testing);
    assert_true (data.partitions[1].locked);

    unowned var stick = snapshot.drive (DRIVES + "stick");
    assert_true (stick.is_external);
    assert_cmpuint (stick.volumes ().length, CompareOperator.EQ, 1);
    assert_cmpuint (snapshot.drive (DRIVES + "reader").volumes ().length, CompareOperator.EQ, 0);

    var home = snapshot.volumes[BLOCKS + "loop0"];
    assert_cmpstr (home.content ().label, CompareOperator.EQ, "sam");
    assert_true (home.mounted);
}

void test_live () {
    assert_true (Live.command_line_is_live ("BOOT_IMAGE=/vmlinuz root=live:CDLABEL=OCULUS rd.live.image quiet\n"));
    assert_false (Live.command_line_is_live ("root=UUID=1234 rd.live.ram=1 ro"));
}

void test_proposal () {
    var proposal = Proposal.whole_drive (64 * GIB);
    assert_null (proposal.problem ());
    assert_cmpuint (proposal.parts.length, CompareOperator.EQ, 3);
    assert_true (proposal.offset_of (0) == 1024 * 1024);
    assert_true (proposal.offset_of (1) == proposal.offset_of (0) + Proposal.EFI_SIZE);
    assert_true (proposal.offset_of (2) + proposal.size_of (proposal.parts[2]) == 64 * GIB - 1024 * 1024);

    proposal.add_data (40 * GIB);
    assert_nonnull (proposal.problem ());
    proposal.parts[3].size = 2 * GIB;
    assert_null (proposal.problem ());
    proposal.move_up (3);
    assert_cmpint (proposal.parts[2].role, CompareOperator.EQ, Proposal.Role.DATA);
    assert_true (proposal.offset_of (3) == proposal.offset_of (2) + 2 * GIB);

    assert_nonnull (Proposal.whole_drive (29 * GIB).problem ());
    assert_null (Proposal.whole_drive (30 * GIB).problem ());
}

void test_alongside () {
    var windows = new Disks.Volume () { offset = GIB, size = 200 * GIB, fstype = "ntfs" };
    var shrinking = new Alongside.Room () { shrink = windows, free_start = 201 * GIB, free = 10 * GIB, smallest = 120 * GIB };
    var free = new Alongside.Room () { free_start = 300 * GIB, free = 35 * GIB };
    var rooms = new GenericArray<Alongside.Room> ();
    rooms.add (shrinking);
    rooms.add (free);

    assert_true (shrinking.maximum == 90 * GIB);
    assert_true (Alongside.best (rooms, 32 * GIB) == free);
    assert_true (Alongside.best (rooms, 60 * GIB) == shrinking);
    assert_null (Alongside.best (rooms, 100 * GIB));
    assert_true (shrinking.shrunk_size (60 * GIB) == 150 * GIB);
    assert_true (shrinking.proposal (60 * GIB).start == 151 * GIB);
    assert_true (shrinking.shrunk_size (10 * GIB) == 200 * GIB);
}

void test_icons () {
    var drive = new Disks.Drive () { rotation_rate = 7200 };
    assert_cmpstr (drive.icon_name, CompareOperator.EQ, "drive-harddisk");
    drive.rotation_rate = -1;
    assert_cmpstr (drive.icon_name, CompareOperator.EQ, "drive-harddisk");
    drive.rotation_rate = 0;
    assert_cmpstr (drive.icon_name, CompareOperator.EQ, "drive-harddisk-solidstate");

    drive.nvme = true;
    assert_cmpstr (drive.icon_name, CompareOperator.EQ, "oculus-drive-nvme");

    var usb = new Disks.Drive () { connection_bus = "usb", removable = true };
    assert_cmpstr (usb.icon_name, CompareOperator.EQ, "oculus-drive-usb");
    usb.media_removable = true;
    assert_cmpstr (usb.icon_name, CompareOperator.EQ, "drive-removable-media-usb");
    usb.media_compatibility = { "flash_sd" };
    assert_cmpstr (usb.icon_name, CompareOperator.EQ, "media-flash");

    var card = new Disks.Drive () { connection_bus = "sdio", removable = true };
    assert_cmpstr (card.icon_name, CompareOperator.EQ, "media-flash");

    /* Soldered eMMC is not a card */
    var emmc = new Disks.Drive () { connection_bus = "sdio", media_compatibility = { "flash_mmc" } };
    emmc.removable = false;
    assert_cmpstr (emmc.icon_name, CompareOperator.NE, "media-flash");
}

void test_protection () {
    var protection = new Protection (snapshot);

    foreach (unowned var name in new string[] { "nvme0n1p1", "nvme0n1p2", "nvme0n1p3", "loop0", "dm_0" }) {
        assert_nonnull (protection.volume_reason (snapshot.volumes[BLOCKS + name]));
    }

    foreach (unowned var name in new string[] { "sda1", "sda2", "sdb" }) {
        assert_null (protection.volume_reason (snapshot.volumes[BLOCKS + name]));
    }

    assert_nonnull (protection.drive_reason (snapshot.drive (DRIVES + "system")));
    assert_null (protection.drive_reason (snapshot.drive (DRIVES + "data")));
    assert_null (protection.drive_reason (snapshot.drive (DRIVES + "stick")));
}

void test_layout () {
    unowned var data = snapshot.drive (DRIVES + "data");
    var segments = Layout.segments (data);
    assert_cmpuint (segments.length, CompareOperator.EQ, 3);
    assert_true (segments[2].free);
    assert_true (segments[2].offset == Layout.MIB + 1300 * GIB);
    assert_true (segments[2].offset + segments[2].size == 2000 * GIB - Layout.MIB);

    /* Only the last partition has room to grow into */
    assert_true (Layout.maximum_size (data, data.partitions[0]) == data.partitions[0].size);
    assert_true (Layout.maximum_size (data, data.partitions[1]) == 2000 * GIB - Layout.MIB - data.partitions[1].offset);

    var stick = Layout.segments (snapshot.drive (DRIVES + "stick"));
    assert_cmpuint (stick.length, CompareOperator.EQ, 1);
}

void test_resize () {
    const uint64 BTRFS = Filesystems.ONLINE_SHRINK | Filesystems.ONLINE_GROW;
    const uint64 EXT4 = Filesystems.OFFLINE_SHRINK | Filesystems.OFFLINE_GROW | Filesystems.ONLINE_GROW;
    const uint64 NTFS = Filesystems.OFFLINE_SHRINK | Filesystems.OFFLINE_GROW;

    assert_cmpint (Filesystems.resize_method (BTRFS, true, true, false), CompareOperator.EQ, Filesystems.ResizeMethod.ONLINE);
    assert_cmpint (Filesystems.resize_method (BTRFS, false, true, false), CompareOperator.EQ, Filesystems.ResizeMethod.ONLINE_AFTER_MOUNT);
    assert_cmpint (Filesystems.resize_method (EXT4, true, false, false), CompareOperator.EQ, Filesystems.ResizeMethod.ONLINE);
    assert_cmpint (Filesystems.resize_method (EXT4, true, true, false), CompareOperator.EQ, Filesystems.ResizeMethod.OFFLINE_AFTER_UNMOUNT);
    /* A system volume cannot be unmounted */
    assert_cmpint (Filesystems.resize_method (EXT4, true, true, true), CompareOperator.EQ, Filesystems.ResizeMethod.NOT_SUPPORTED);
    assert_cmpint (Filesystems.resize_method (NTFS, false, true, false), CompareOperator.EQ, Filesystems.ResizeMethod.OFFLINE);
    assert_cmpint (Filesystems.resize_method (0, false, false, false), CompareOperator.EQ, Filesystems.ResizeMethod.NOT_SUPPORTED);

    assert_true (Filesystems.minimum_size (100 * GIB, 1000 * GIB, true) == 200 * GIB);
    assert_true (Filesystems.minimum_size (100 * GIB, 1000 * GIB, false) == 105 * GIB);
}

void test_home_size () {
    var range = HomeSize.range (700 * GIB, 500 * GIB, 200 * GIB, 1000 * GIB);
    assert_true (range.minimum == 550 * GIB);
    assert_true (range.maximum == 800 * GIB);

    /* Less free than the reserve: it cannot grow */
    range = HomeSize.range (700 * GIB, 500 * GIB, 40 * GIB, 1000 * GIB);
    assert_true (range.maximum == 700 * GIB);
}

int main (string[] args) {
    fixtures = args[1];
    /* Test.init gets only the program's name: the fixture directory is not one of its options */
    unowned string[] program = args[0:1];
    Test.init (ref program);
    Test.add_func ("/model/proposal", test_proposal);
    Test.add_func ("/model/alongside", test_alongside);
    Test.add_func ("/model/live", test_live);
    TestSuite.get_root ().add (new TestCase ("parser", set_up, (fixture) => test_parser (), tear_down));
    Test.add_func ("/icons", test_icons);
    TestSuite.get_root ().add (new TestCase ("protection", set_up, (fixture) => test_protection (), tear_down));
    TestSuite.get_root ().add (new TestCase ("layout", set_up, (fixture) => test_layout (), tear_down));
    Test.add_func ("/resize", test_resize);
    Test.add_func ("/home-size", test_home_size);
    return Test.run ();
}
