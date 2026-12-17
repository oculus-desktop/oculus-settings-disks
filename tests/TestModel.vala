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

void test_parser () {
    var snapshot = load ();
    assert_cmpuint (snapshot.drives.length, CompareOperator.EQ, 5);

    unowned var system = snapshot.drive (DRIVES + "system");
    assert_cmpuint (system.partitions.length, CompareOperator.EQ, 3);
    assert_cmpstr (system.table_type, CompareOperator.EQ, "gpt");
    assert (system.health.state == HealthState.GOOD);
    assert_cmpuint ((uint) system.health.power_on_seconds, CompareOperator.EQ, 2150 * 3600);

    unowned var data = snapshot.drive (DRIVES + "data");
    assert (data.health.state == HealthState.WARNING);
    assert (data.health.testing);
    assert (data.partitions[1].locked);

    unowned var stick = snapshot.drive (DRIVES + "stick");
    assert (stick.is_external);
    assert_cmpuint (stick.volumes ().length, CompareOperator.EQ, 1);
    assert_cmpuint (snapshot.drive (DRIVES + "reader").volumes ().length, CompareOperator.EQ, 0);

    var home = snapshot.volumes[BLOCKS + "loop0"];
    assert_cmpstr (home.content ().label, CompareOperator.EQ, "sam");
    assert (home.mounted);
}

void test_live () {
    assert (Live.command_line_is_live ("BOOT_IMAGE=/vmlinuz root=live:CDLABEL=OCULUS rd.live.image quiet\n"));
    assert (!Live.command_line_is_live ("root=UUID=1234 rd.live.ram=1 ro"));
}

void test_proposal () {
    var proposal = Proposal.whole_drive (64 * GIB);
    assert (proposal.problem () == null);
    assert_cmpuint (proposal.parts.length, CompareOperator.EQ, 3);
    assert (proposal.offset_of (0) == 1024 * 1024);
    assert (proposal.offset_of (1) == proposal.offset_of (0) + Proposal.EFI_SIZE);
    assert (proposal.offset_of (2) + proposal.size_of (proposal.parts[2]) == 64 * GIB - 1024 * 1024);

    proposal.add_data (40 * GIB);
    assert (proposal.problem () != null);
    proposal.parts[3].size = 2 * GIB;
    assert (proposal.problem () == null);
    proposal.move_up (3);
    assert (proposal.parts[2].role == Proposal.Role.DATA);
    assert (proposal.offset_of (3) == proposal.offset_of (2) + 2 * GIB);

    assert (Proposal.whole_drive (29 * GIB).problem () != null);
    assert (Proposal.whole_drive (30 * GIB).problem () == null);
}

void test_alongside () {
    var windows = new Disks.Volume () { offset = GIB, size = 200 * GIB, fstype = "ntfs" };
    var shrinking = new Alongside.Room () { shrink = windows, free_start = 201 * GIB, free = 10 * GIB, smallest = 120 * GIB };
    var free = new Alongside.Room () { free_start = 300 * GIB, free = 35 * GIB };
    var rooms = new GenericArray<Alongside.Room> ();
    rooms.add (shrinking);
    rooms.add (free);

    assert (shrinking.maximum == 90 * GIB);
    assert (Alongside.best (rooms, 32 * GIB) == free);
    assert (Alongside.best (rooms, 60 * GIB) == shrinking);
    assert (Alongside.best (rooms, 100 * GIB) == null);
    assert (shrinking.shrunk_size (60 * GIB) == 150 * GIB);
    assert (shrinking.proposal (60 * GIB).start == 151 * GIB);
    assert (shrinking.shrunk_size (10 * GIB) == 200 * GIB);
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
    assert (emmc.icon_name != "media-flash");
}

void test_protection () {
    var snapshot = load ();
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
    var snapshot = load ();
    unowned var data = snapshot.drive (DRIVES + "data");
    var segments = Layout.segments (data);
    assert_cmpuint (segments.length, CompareOperator.EQ, 3);
    assert (segments[2].free);
    assert (segments[2].offset == Layout.MIB + 1300 * GIB);
    assert (segments[2].offset + segments[2].size == 2000 * GIB - Layout.MIB);

    /* Only the last partition has room to grow into */
    assert (Layout.maximum_size (data, data.partitions[0]) == data.partitions[0].size);
    assert (Layout.maximum_size (data, data.partitions[1]) == 2000 * GIB - Layout.MIB - data.partitions[1].offset);

    var stick = Layout.segments (snapshot.drive (DRIVES + "stick"));
    assert_cmpuint (stick.length, CompareOperator.EQ, 1);
}

void test_resize () {
    const uint64 BTRFS = Filesystems.ONLINE_SHRINK | Filesystems.ONLINE_GROW;
    const uint64 EXT4 = Filesystems.OFFLINE_SHRINK | Filesystems.OFFLINE_GROW | Filesystems.ONLINE_GROW;
    const uint64 NTFS = Filesystems.OFFLINE_SHRINK | Filesystems.OFFLINE_GROW;

    assert (Filesystems.resize_method (BTRFS, true, true, false) == Filesystems.ResizeMethod.ONLINE);
    assert (Filesystems.resize_method (BTRFS, false, true, false) == Filesystems.ResizeMethod.ONLINE_AFTER_MOUNT);
    assert (Filesystems.resize_method (EXT4, true, false, false) == Filesystems.ResizeMethod.ONLINE);
    assert (Filesystems.resize_method (EXT4, true, true, false) == Filesystems.ResizeMethod.OFFLINE_AFTER_UNMOUNT);
    /* A system volume cannot be unmounted */
    assert (Filesystems.resize_method (EXT4, true, true, true) == Filesystems.ResizeMethod.NOT_SUPPORTED);
    assert (Filesystems.resize_method (NTFS, false, true, false) == Filesystems.ResizeMethod.OFFLINE);
    assert (Filesystems.resize_method (0, false, false, false) == Filesystems.ResizeMethod.NOT_SUPPORTED);

    assert (Filesystems.minimum_size (100 * GIB, 1000 * GIB, true) == 200 * GIB);
    assert (Filesystems.minimum_size (100 * GIB, 1000 * GIB, false) == 105 * GIB);
}

void test_home_size () {
    var range = HomeSize.range (700 * GIB, 500 * GIB, 200 * GIB, 1000 * GIB);
    assert (range.minimum == 550 * GIB);
    assert (range.maximum == 800 * GIB);

    /* Less free than the reserve: it cannot grow */
    range = HomeSize.range (700 * GIB, 500 * GIB, 40 * GIB, 1000 * GIB);
    assert (range.maximum == 700 * GIB);
}

int main (string[] args) {
    fixtures = args[1];
    /* Test.init gets only the program's name: the fixture directory is not one of its options */
    unowned string[] program = args[0:1];
    Test.init (ref program);
    Test.add_func ("/model/proposal", test_proposal);
    Test.add_func ("/model/alongside", test_alongside);
    Test.add_func ("/model/live", test_live);
    Test.add_func ("/parser", test_parser);
    Test.add_func ("/icons", test_icons);
    Test.add_func ("/protection", test_protection);
    Test.add_func ("/layout", test_layout);
    Test.add_func ("/resize", test_resize);
    Test.add_func ("/home-size", test_home_size);
    return Test.run ();
}
