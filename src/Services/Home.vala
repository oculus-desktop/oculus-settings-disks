/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The signed-in user's systemd-homed home, when it is an image whose size can be changed */
public class Disks.Home : Object {
    public string user = "";
    public uint64 size = 0;
    public uint64 floor = 0;
    public HomeSize.Range range;

    /* Null unless the home is an active LUKS image with Btrfs inside: the only kind that resizes both ways in use */
    public static async Home? load () {
        try {
            var connection = yield Bus.get (BusType.SYSTEM);
            var user = Environment.get_user_name ();
            var reply = yield connection.call (
                "org.freedesktop.home1", "/org/freedesktop/home1", "org.freedesktop.home1.Manager",
                "GetUserRecordByName", new Variant ("(s)", user), new VariantType ("(sbo)"), DBusCallFlags.NONE, -1
            );
            var parser = new Json.Parser ();
            parser.load_from_data (reply.get_child_value (0).get_string ());
            var record = parser.get_root ().get_object ();

            var status = first_object (record, "status");
            var binding = first_object (record, "binding");
            if (status == null || binding == null
                || status.get_string_member_with_default ("fileSystemType", "") != "btrfs") {
                return null;
            }

            var image = binding.get_string_member_with_default ("imagePath", "");
            if (!image.has_suffix (".home")) {
                return null;
            }

            var home = new Home ();
            home.user = user;
            home.size = status.get_int_member_with_default ("diskSize", 0);
            home.floor = status.get_int_member_with_default ("diskFloor", 0);
            if (home.size == 0 || home.floor == 0) {
                return null;
            }

            var info = yield File.new_for_path (Path.get_dirname (image)).query_filesystem_info_async (
                FileAttribute.FILESYSTEM_SIZE + "," + FileAttribute.FILESYSTEM_FREE
            );
            home.range = HomeSize.range (
                home.size, home.floor,
                info.get_attribute_uint64 (FileAttribute.FILESYSTEM_FREE),
                info.get_attribute_uint64 (FileAttribute.FILESYSTEM_SIZE)
            );
            return home;
        } catch (Error e) {
            debug ("No resizable home: %s", e.message);
            return null;
        }
    }

    /* The record keys these by machine ID */
    private static unowned Json.Object? first_object (Json.Object record, string member) {
        if (!record.has_member (member)) {
            return null;
        }

        unowned var by_machine = record.get_object_member (member);
        foreach (unowned var name in by_machine.get_members ()) {
            return by_machine.get_object_member (name);
        }

        return null;
    }

    public async void resize (uint64 new_size) throws Error {
        var connection = yield Bus.get (BusType.SYSTEM);
        try {
            yield connection.call (
                "org.freedesktop.home1", "/org/freedesktop/home1", "org.freedesktop.home1.Manager",
                "ResizeHome", new Variant ("(sts)", user, new_size, "{}"), null,
                DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, int.MAX
            );
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            throw e;
        }
    }
}
