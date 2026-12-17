# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
# SPDX-License-Identifier: GPL-3.0-or-later
"""The helper's decisions, with the commands it would run recorded instead of run."""
import importlib.machinery
import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("helper", os.path.join(HERE, "..", "helper", "oculus-disks-helper"))
helper = importlib.util.module_from_spec(importlib.util.spec_from_loader("helper", loader))
loader.exec_module(helper)

GIB = 1 << 30


class Runner:
    def __init__(self, tree, partitions=()):
        self.tree = tree
        self.partitions = list(partitions)
        self.commands = []
        self.inputs = []

    def __call__(self, argv, stdin=None):
        self.commands.append(argv)
        self.inputs.append(stdin)
        if argv[0] == "lsblk":
            return json.dumps({"blockdevices": [self.tree]})
        if argv[0] == "sfdisk" and argv[1] == "--json":
            return json.dumps({"partitiontable": {"sectorsize": 512, "lastlba": 4194270,
                                                  "partitions": self.partitions}})
        if argv[1:2] == ["luksUUID"]:
            return "1234\n"
        return ""

    def ran(self, name):
        return [c for c in self.commands if c[0] == name]


def volume(**extra):
    node = {"path": "/dev/sda1", "type": "part", "fstype": "btrfs", "mountpoints": [None], "size": GIB,
            "pkname": "sda", "partn": 1, "ro": False}
    node.update(extra)
    return node


class Disks:
    """A stand-in for the helper's UDisks calls, recording the ones that change something"""

    def __init__(self, entries=(), mounted=(), unlocked=()):
        self.entries = {}
        for path, kind in entries:
            self.entries.setdefault(path, []).append((kind, kind))
        self.mounts = set(mounted)
        self.unlocked = dict(unlocked)
        self.changes = []

    def resolve(self, device):
        return os.path.basename(device)

    def cleartext(self, path):
        return self.unlocked.get(path)

    def mounted(self, path):
        return path in self.mounts

    def configuration(self, path):
        return self.entries.get(path, [])

    def __getattr__(self, name):
        return lambda *arguments: self.changes.append((name,) + arguments)


class Protection(unittest.TestCase):
    @unittest.skipUnless(os.path.exists("/usr/bin/lsblk"), "needs lsblk")
    def test_lsblk_answers_with_a_tree(self):
        seen = []
        helper.device_tree("/dev/null", lambda argv: seen.append(argv) or '{"blockdevices": [{}]}')
        self.assertIn("--tree", seen[0])
        self.assertTrue(seen[0][seen[0].index("--output") + 1].startswith("NAME,"))

    def test_system_mounts_refused_through_layers(self):
        tree = volume(fstype="crypto_LUKS", children=[volume(type="crypt", mountpoints=["/var/home/sam"])])
        self.assertIsNotNone(helper.protection_reason(tree))

    def test_swap_refused(self):
        self.assertIsNotNone(helper.protection_reason(volume(mountpoints=["[SWAP]"])))

    def test_data_drive_allowed(self):
        self.assertIsNone(helper.protection_reason(volume(mountpoints=["/var/mnt/Games", "/run/media/sam/x"])))

    def test_encrypting_the_system_changes_nothing(self):
        runner = Runner(volume(mountpoints=["/sysroot"]))
        with self.assertRaises(helper.Refused):
            helper.encrypt("/dev/sda1", "secret", runner)
        self.assertEqual([c[0] for c in runner.commands], ["lsblk"])


class Room(unittest.TestCase):
    def test_shrinkable(self):
        for fstype in ("btrfs", "ext4", "ntfs"):
            self.assertEqual(helper.room_plan(fstype, None, None), "shrink")

    def test_fixed_size_needs_free_space_after(self):
        self.assertEqual(helper.room_plan("xfs", GIB, GIB + helper.HEADER_ROOM), "grow")
        with self.assertRaises(helper.Refused):
            helper.room_plan("exfat", GIB, GIB)
        with self.assertRaises(helper.Refused):
            helper.room_plan("vfat", None, None)

    def test_partition_geometry(self):
        runner = Runner(volume(), [{"node": "/dev/sda1", "start": 2048, "size": 2048},
                                   {"node": "/dev/sda2", "start": 8192, "size": 2048}])
        self.assertEqual(helper.partition_geometry("/dev/sda", 1, runner), (4096 * 512, 8192 * 512))
        self.assertEqual(helper.partition_geometry("/dev/sda", 2, runner), (10240 * 512, 4194271 * 512))


class Jobs(unittest.TestCase):
    def setUp(self):
        self.disks = Disks(entries=[("sda1", "crypttab"), ("dm-0", "fstab")], mounted=["dm-0"],
                           unlocked=[("sda1", "dm-0")])
        self.released = [("unmount", "dm-0"), ("remove_configuration", "dm-0", "fstab"),
                         ("remove_configuration", "sda1", "crypttab"), ("lock", "sda1")]

    def test_delete_releases_first(self):
        helper.delete("/dev/sda1", Runner(volume(fstype="crypto_LUKS")), self.disks)
        self.assertEqual(self.disks.changes, self.released + [("delete_partition", "sda1")])

    def test_format_encrypted(self):
        helper.format_volume("/dev/sda1", "btrfs", "Games", "secret", Runner(volume()), self.disks)
        self.assertEqual(self.disks.changes[:-1], self.released)
        self.assertEqual(self.disks.changes[-1], ("format", "sda1", "btrfs", {
            "update-partition-type": True, "label": "Games", "take-ownership": True,
            "encrypt.passphrase": "secret", "encrypt.type": "luks2"}))

    def test_erase_releases_every_partition(self):
        tree = volume(path="/dev/sda", type="disk", fstype=None,
                      children=[volume(path="/dev/sda1", fstype="crypto_LUKS")])
        helper.erase("/dev/sda", "gpt", Runner(tree), self.disks)
        self.assertEqual(self.disks.changes, self.released + [("format", "sda", "gpt", {})])

    def test_system_drive_untouched(self):
        tree = volume(path="/dev/sda", type="disk", children=[volume(mountpoints=["/sysroot"])])
        for job in (lambda: helper.erase("/dev/sda", "gpt", Runner(tree), self.disks),
                    lambda: helper.delete("/dev/sda1", Runner(volume(mountpoints=["/boot"])), self.disks),
                    lambda: helper.format_volume("/dev/sda1", "ext4", "", "", Runner(volume(mountpoints=["/"])),
                                                 self.disks)):
            with self.assertRaises(helper.Refused):
                job()
        self.assertEqual(self.disks.changes, [])


class Move(unittest.TestCase):
    def table(self, label="gpt"):
        return {"label": label, "sectorsize": 512, "firstlba": 2048, "lastlba": 4194270, "partitions": [
            {"node": "/dev/sda1", "start": 4096, "size": 2048},
            {"node": "/dev/sda2", "start": 10240, "size": 2048},
        ]}

    def test_target(self):
        self.assertEqual(helper.move_target(self.table(), 1, 1 << 20), 2048)
        # Over its own old place is what a small move does
        self.assertEqual(helper.move_target(self.table(), 1, 3 << 20), 6144)

    def test_refused(self):
        for start in (2 << 20, 5 << 20, (1 << 20) + 512, 0, 3000 << 20):
            with self.assertRaises(helper.Refused):
                helper.move_target(self.table(), 1, start)
        with self.assertRaises(helper.Refused):
            helper.move_target(self.table("dos"), 1, 1 << 20)

    def test_in_use_refused(self):
        for extra in ({"mountpoints": ["/run/media/sam/x"]}, {"children": [volume(type="crypt")]},
                      {"mountpoints": ["/var/home"]}):
            runner = Runner(volume(**extra))
            with self.assertRaises(helper.Refused):
                helper.move("/dev/sda1", 1 << 20, runner, lambda: True)
            self.assertEqual(runner.ran("systemd-run"), [])

    def test_ntfs_start(self):
        # 512-byte sectors, 3 of them in the filesystem: the copy of the boot sector is the fourth
        boot = bytearray(512)
        boot[3:11] = b"NTFS    "
        boot[0x0B:0x0D] = (512).to_bytes(2, "little")
        boot[0x28:0x30] = (3).to_bytes(8, "little")
        with tempfile.NamedTemporaryFile() as image:
            image.write(boot + bytes(1024) + boot)
            image.flush()
            helper.set_ntfs_start(image.name, 4096)
            with open(image.name, "rb") as written:
                data = written.read()
        for offset in (0, 3 * 512):
            self.assertEqual(data[offset + 0x1C:offset + 0x20], (4096).to_bytes(4, "little"))
        with tempfile.NamedTemporaryFile() as other:
            other.write(bytes(512))
            other.flush()
            helper.set_ntfs_start(other.name, 4096)
            with open(other.name, "rb") as written:
                self.assertEqual(written.read(), bytes(512))

    def test_battery_refused(self):
        with self.assertRaises(helper.Refused):
            helper.move("/dev/sda1", 1 << 20, Runner(volume()), lambda: False)


class Encrypt(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        helper.RUN_DIR = os.path.join(self.directory.name, "run")
        helper.PENDING_DIR = os.path.join(self.directory.name, "pending")

    def tearDown(self):
        self.directory.cleanup()

    def test_order_and_secrets(self):
        runner = Runner(volume(mountpoints=["/run/media/sam/x"]), [{"node": "/dev/sda1", "start": 2048,
                                                                   "size": GIB // 512}])
        self.assertEqual(helper.encrypt("/dev/sda1", "secret", runner, Disks()), {"uuid": "1234"})
        names = [c[0] for c in runner.commands]
        self.assertLess(names.index("umount"), names.index("btrfs"))
        self.assertLess(names.index("btrfs"), names.index("cryptsetup"))
        self.assertIn("--init-only", runner.ran("cryptsetup")[0])
        # The passphrase is never on a command line
        self.assertFalse(any("secret" in argument for command in runner.commands for argument in command))
        self.assertTrue(os.path.exists(os.path.join(helper.PENDING_DIR, "1234")))
        self.assertEqual(os.stat(os.path.join(helper.RUN_DIR, "1234.key")).st_mode & 0o777, 0o600)

    def test_leftover_signature_refused_before_shrinking(self):
        class Traces(Runner):
            def __call__(self, argv, stdin=None):
                if argv[0] == "wipefs":
                    return json.dumps({"signatures": [{"type": "btrfs"}, {"type": "dos"}]})
                return super().__call__(argv, stdin)

        runner = Traces(volume())
        with self.assertRaisesRegex(helper.Refused, "earlier format"):
            helper.encrypt("/dev/sda1", "secret", runner)
        self.assertFalse(runner.ran("btrfs"))

    def test_marker_stays_until_it_finishes(self):
        os.makedirs(helper.RUN_DIR)
        os.makedirs(helper.PENDING_DIR)
        marker = os.path.join(helper.PENDING_DIR, "abcd")
        open(marker, "w").close()
        with self.assertRaises(helper.Refused):
            helper.reencrypt("abcd", "luks-abcd", ["sh", "-c", "echo half; exit 1"])
        self.assertTrue(os.path.exists(marker))
        helper.reencrypt("abcd", "luks-abcd", ["sh", "-c", "echo 1; echo 2"])
        self.assertFalse(os.path.exists(marker))
        with open(os.path.join(helper.RUN_DIR, "abcd.progress")) as handle:
            self.assertEqual(handle.read(), "2\n")

    def test_already_encrypted(self):
        with self.assertRaises(helper.Refused):
            helper.encrypt("/dev/sda1", "secret", Runner(volume(fstype="crypto_LUKS")))


class SystemVolume(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        helper.RUN_DIR = self.directory.name
        helper.PENDING_DIR = os.path.join(self.directory.name, "pending")
        self.cmdline = os.path.join(self.directory.name, "cmdline")
        with open(self.cmdline, "w") as handle:
            handle.write("rhgb quiet oculus.encrypt=fs-uuid:luks-uuid\n")

    def tearDown(self):
        self.directory.cleanup()

    def test_refused_on_battery(self):
        def runner(argv, stdin=None):
            if argv[0] == "findmnt":
                return "/dev/sda2\n" if argv[-1] == "/boot" else "/dev/sda1\n"
            self.assertEqual(argv[0], "lsblk")
            return json.dumps({"blockdevices": [volume(mountpoints=["/sysroot"], uuid="fs-uuid")]})

        with self.assertRaisesRegex(helper.Refused, "charger"):
            helper.schedule_os_encrypt("/dev/sda1", runner, mains=lambda: False)

    def test_refused_without_a_boot_partition(self):
        def runner(argv, stdin=None):
            if argv[0] == "findmnt":
                return "/dev/sda1\n"
            self.assertEqual(argv[0], "lsblk")
            return json.dumps({"blockdevices": [volume(mountpoints=["/sysroot"], uuid="fs-uuid")]})

        with self.assertRaisesRegex(helper.Refused, "separate /boot"):
            helper.schedule_os_encrypt("/dev/sda1", runner, mains=lambda: True)

    def test_failure_only_removes_the_request(self):
        runner = Runner(volume())
        self.assertEqual(helper.finish_os_encrypt(runner, self.cmdline, mapper="/nonexistent"), {"encrypted": False})
        self.assertEqual(runner.commands, [["rpm-ostree", "kargs", "--delete-if-present=oculus.encrypt=fs-uuid:luks-uuid"]])

    def test_success_unlocks_at_every_start(self):
        key = os.path.join(self.directory.name, "root.key")
        with open(key, "w") as handle:
            handle.write("secret")
        runner = Runner(volume())
        helper.finish_os_encrypt(runner, self.cmdline, mapper=self.cmdline)
        self.assertIn("--append-if-missing=rd.luks.name=luks-uuid=oculus-root", runner.commands[0])
        unit = runner.ran("systemd-run")[0]
        self.assertIn("oculus-root", unit)
        self.assertFalse(runner.ran("cryptsetup"))


class Arguments(unittest.TestCase):
    def test_only_block_devices(self):
        with self.assertRaises((helper.Refused, OSError)):
            helper.block_device("/etc/passwd")

    def test_unknown_command(self):
        self.assertEqual(helper.main(["rm", "-rf"]), 2)


if __name__ == "__main__":
    unittest.main()
