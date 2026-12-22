# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
# SPDX-License-Identifier: GPL-3.0-or-later
"""The helper's decisions, with the commands it would run recorded instead of run."""
import importlib.machinery
import importlib.util
import json
import os
import struct
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("helper", os.path.join(HERE, "..", "helper", "oculus-disks-helper"))
helper = importlib.util.module_from_spec(importlib.util.spec_from_loader("helper", loader))
loader.exec_module(helper)

GIB = 1 << 30


class Account:
    def __init__(self, name, gecos="", uid=60000):
        self.pw_name, self.pw_gecos, self.pw_uid = name, gecos, uid


class Homes(unittest.TestCase):
    def setUp(self):
        self.homes = tempfile.TemporaryDirectory()
        self.addCleanup(self.homes.cleanup)
        for folder in ("sam.homedir", "sam", "lee", "lost+found", ".lee.migrating"):
            os.mkdir(os.path.join(self.homes.name, folder))
        open(os.path.join(self.homes.name, "kim.home"), "w").close()
        self.accounts = {"sam": Account("sam", "Sam Lee,,,"), "kim": Account("kim"), "lee": Account("lee")}

    def test_each_user_once_without_leftovers(self):
        folders = helper.home_folders(self.homes.name, self.accounts.__getitem__)
        self.assertEqual(sorted(folders), ["kim", "lee", "sam"])
        self.assertEqual(folders["sam"], (os.path.join(self.homes.name, "sam.homedir"), "Sam Lee"))
        self.assertEqual(folders["kim"][1], "kim")

    def test_only_the_callers_own_is_measured(self):
        measured = []
        result = helper.own_home_size(1000, self.homes.name, self.accounts.__getitem__,
                                      lambda uid: self.accounts["sam"], lambda path: measured.append(path) or (5, 9))
        self.assertEqual(result, {"size": 5, "uncompressed": 9, "others": True})
        self.assertEqual(measured, [os.path.join(self.homes.name, "sam.homedir")])

    def test_a_compressed_extent_counts_once_at_its_size_on_disk(self):
        def item(uncompressed, kind, rest):
            return bytes(8) + struct.pack("<Q", uncompressed) + bytes(4) + bytes([kind]) + rest

        extent = item(131072, 1, struct.pack("<4Q", 4096, 8192, 0, 131072))
        extents = {}
        self.assertEqual(helper.add_extent(extent, extents), (0, 0))
        helper.add_extent(extent, extents)
        self.assertEqual(extents, {4096: (8192, 131072)})
        self.assertEqual(helper.add_extent(item(40, 0, b"hello"), extents), (5, 40))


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


class GamesDrive(unittest.TestCase):
    UUID = "0a1b2c3d-4e5f-6789-abcd-ef0123456789"

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.flags = os.path.join(self.directory.name, "game-drives.d")

    def flagged(self):
        return sorted(os.listdir(self.flags)) if os.path.isdir(self.flags) else []

    def test_flag_on_and_off_by_uuid_wherever_it_is_mounted(self):
        runner = Runner(volume(fstype="exfat", uuid=self.UUID, mountpoints=["/run/media/sam/Data"]))
        self.assertEqual(helper.games_drive("/dev/sda1", "on", runner, self.flags), {"uuid": self.UUID, "games": True})
        self.assertEqual(self.flagged(), [self.UUID])
        helper.games_drive("/dev/sda1", "off", runner, self.flags)
        self.assertEqual(self.flagged(), [])

    def test_off_when_it_was_never_on(self):
        runner = Runner(volume(fstype="ext4", uuid=self.UUID))
        helper.games_drive("/dev/sda1", "off", runner, self.flags)

    def test_system_volumes_are_refused(self):
        for mount in ("/", "/var/home/sam", "/boot", "[SWAP]"):
            with self.assertRaises(helper.Refused):
                helper.games_drive("/dev/sda1", "on", Runner(volume(uuid=self.UUID, mountpoints=[mount])), self.flags)
        self.assertEqual(self.flagged(), [])

    def test_nothing_without_a_filesystem_or_with_an_unsafe_uuid(self):
        for node in (volume(fstype=None, uuid=self.UUID), volume(fstype="crypto_LUKS", uuid=self.UUID),
                     volume(uuid=None), volume(uuid="../../etc/passwd"), volume(uuid="a/b")):
            with self.assertRaises(helper.Refused):
                helper.games_drive("/dev/sda1", "on", Runner(node), self.flags)
        self.assertEqual(self.flagged(), [])

    def test_only_on_or_off(self):
        with self.assertRaises(helper.Refused):
            helper.games_drive("/dev/sda1", "maybe", Runner(volume(uuid=self.UUID)), self.flags)

    def test_deleting_forgets_the_flag(self):
        helper.games_drive("/dev/sda1", "on", Runner(volume(uuid=self.UUID)), self.flags)
        tree = volume(uuid=self.UUID)
        helper.unflag_games(tree, self.flags)
        self.assertEqual(self.flagged(), [])
        helper.unflag_games(tree, self.flags)  # twice is fine

    def test_games_drive_is_a_command_of_two_arguments(self):
        self.assertEqual(helper.main(["games-drive", "/dev/null"]), 2)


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

    def test_passphrase_stays_with_the_boot_step_until_encrypted(self):
        with open(os.path.join(self.directory.name, "root.key"), "w") as handle:
            handle.write("secret")
        runner = Runner(volume())
        helper.finish_os_encrypt(self.encrypting(runner, True), self.cmdline, mapper=self.cmdline)
        self.assertIn("oculus-root", runner.ran("systemd-run")[0])
        self.assertFalse(runner.ran("rpm-ostree"))

        helper.reencrypt("luks-uuid", "oculus-root", ["true"], self.encrypting(runner, False), self.cmdline)
        kargs = runner.ran("rpm-ostree")[0]
        self.assertIn("--append-if-missing=rd.luks.name=luks-uuid=oculus-root", kargs)
        self.assertIn("--delete-if-present=oculus.encrypt=fs-uuid:luks-uuid", kargs)
        self.assertFalse(any("tpm2" in word for word in kargs))
        self.assertFalse(runner.ran("systemd-cryptenroll"))

    def tpm_boot(self, key=True):
        with open(self.cmdline, "w") as handle:
            handle.write("oculus.encrypt=fs-uuid:luks-uuid oculus.encrypt.tpm=boot-uuid\n")
        credential = os.path.join(self.directory.name, "encrypt.cred")
        open(credential, "w").close()
        if key:
            with open(os.path.join(self.directory.name, "root.key"), "w") as handle:
                handle.write("some words")
        return credential

    def encrypting(self, runner, mid_way):
        requirements = ["online-reencrypt-v2"] if mid_way else []

        def checked(argv, stdin=None):
            if argv[:2] == ["cryptsetup", "luksDump"]:
                return json.dumps({"config": {"requirements": {"mandatory": requirements}}})
            return runner(argv, stdin)
        return checked

    def test_tpm_waits_until_everything_is_encrypted(self):
        credential = self.tpm_boot()
        runner = Runner(volume())
        helper.finish_os_encrypt(self.encrypting(runner, True), self.cmdline, mapper=self.cmdline,
                                 credential=credential)
        self.assertTrue(runner.ran("systemd-run"))
        self.assertFalse(runner.ran("systemd-cryptenroll"))
        self.assertFalse(runner.ran("rpm-ostree"))
        self.assertTrue(os.path.exists(credential))

        helper.reencrypt("luks-uuid", "oculus-root", ["true"], self.encrypting(runner, False), self.cmdline)
        self.assertIn("--tpm2-pcrs=7", runner.ran("systemd-cryptenroll")[0])
        kargs = runner.ran("rpm-ostree")[0]
        self.assertIn("--delete-if-present=oculus.encrypt.tpm=boot-uuid", kargs)
        self.assertIn("--delete-if-present=oculus.encrypt=fs-uuid:luks-uuid", kargs)
        self.assertIn("--append-if-missing=rd.luks.options=luks-uuid=tpm2-device=auto", kargs)
        self.assertTrue(os.path.exists(credential))

    def test_tpm_enrolls_at_boot_if_that_is_all_that_is_left(self):
        credential = self.tpm_boot()
        runner = Runner(volume())
        helper.finish_os_encrypt(self.encrypting(runner, False), self.cmdline, mapper=self.cmdline,
                                 credential=credential)
        self.assertTrue(runner.ran("systemd-cryptenroll"))
        self.assertFalse(runner.ran("systemd-run"))
        # The new kernel arguments are not in use yet: starting with the old ones again must not need a key typed
        self.assertTrue(os.path.exists(credential))

        with open(self.cmdline, "w") as handle:
            handle.write("rd.luks.name=luks-uuid=oculus-root rd.luks.options=luks-uuid=tpm2-device=auto\n")
        helper.finish_os_encrypt(Runner(volume()), self.cmdline, credential=credential)
        self.assertFalse(os.path.exists(credential))

    def test_the_sealed_key_stays_until_unlocking_has_been_handed_over(self):
        credential = self.tpm_boot()
        with open(self.cmdline, "w") as handle:
            handle.write("root=UUID=fs-uuid\n")
        helper.finish_os_encrypt(Runner(volume()), self.cmdline, credential=credential)
        self.assertTrue(os.path.exists(credential))

    def test_tpm_failure_keeps_nothing_and_does_not_skip(self):
        credential = self.tpm_boot(key=False)
        skipped = os.path.join(self.directory.name, "skipped")
        with open(os.path.join(self.directory.name, "root.failed"), "w") as handle:
            handle.write("the security chip could not unseal the key")
        helper.finish_os_encrypt(Runner(volume()), self.cmdline, mapper="/nonexistent", offer_skipped=skipped,
                                 credential=credential)
        self.assertFalse(os.path.exists(credential))
        self.assertFalse(os.path.exists(skipped))

    def test_empty_passphrase_counts_as_skip(self):
        skipped = os.path.join(self.directory.name, "skipped")
        with open(os.path.join(self.directory.name, "root.failed"), "w") as handle:
            handle.write("skipped")
        helper.finish_os_encrypt(Runner(volume()), self.cmdline, mapper="/nonexistent", offer_skipped=skipped)
        self.assertTrue(os.path.exists(skipped))


class Volume:
    """A LUKS volume's slots and tokens, changed by the cryptsetup commands the helper runs"""

    def __init__(self, fail=()):
        self.slots = {"0": {"type": "luks2"}, "1": {"type": "luks2"}}
        self.tokens = {"0": {"type": "systemd-tpm2", "keyslots": ["0"]},
                       "1": {"type": "systemd-recovery", "keyslots": ["1"]}}
        self.fail = fail
        self.commands = []

    def __call__(self, argv, stdin=None):
        self.commands.append(argv)
        action = argv[1]
        if action in self.fail or any(word in self.fail for word in argv):
            raise helper.Refused(action + " failed")
        if action == "luksUUID":
            return "abcd\n"
        if action == "luksDump":
            return json.dumps({"keyslots": self.slots, "tokens": self.tokens})
        if action == "luksAddKey":
            self.slots[argv[argv.index("--new-key-slot") + 1]] = {"type": "luks2"}
        elif action == "luksKillSlot":
            del self.slots[argv[-1]]
        elif argv[1:3] == ["token", "import"]:
            self.tokens["9"] = json.loads(stdin)
        elif argv[1:3] == ["token", "remove"]:
            del self.tokens[argv[argv.index("--token-id") + 1]]
        return ""


KEY = " ".join("word%c" % letter for letter in "abcdefghijklmnopqrst")


class RecoveryKeys(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        helper.RUN_DIR = os.path.join(self.directory.name, "run")
        helper.SWAP_DIR = os.path.join(self.directory.name, "swap")

    def tearDown(self):
        self.directory.cleanup()

    def add(self, volume, current=""):
        return helper.recovery_add("/dev/sda2", current, volume, generate=lambda: KEY)

    def asked(self, reply):
        return " ".join(reply["words"][position - 1] for position in reply["confirm"])

    def test_old_key_stays_until_the_new_one_is_confirmed(self):
        volume = Volume()
        reply = self.add(volume)
        self.assertEqual(sorted(volume.slots), ["0", "1", "2"])
        with self.assertRaisesRegex(helper.Refused, "words asked for"):
            helper.recovery_commit("/dev/sda2", "no no no", volume)
        self.assertIn("1", volume.slots)

        helper.recovery_commit("/dev/sda2", self.asked(reply).upper(), volume)
        self.assertEqual(sorted(volume.slots), ["0", "2"])
        self.assertEqual(helper.recovery_status("/dev/sda2", volume), {"letters": False, "words": True})
        self.assertEqual(os.listdir(helper.SWAP_DIR), [])

    def test_a_key_that_does_not_open_the_volume_changes_nothing(self):
        volume = Volume(fail=["--test-passphrase"])
        reply = self.add(volume)
        with self.assertRaises(helper.Refused):
            helper.recovery_commit("/dev/sda2", self.asked(reply), volume)
        self.assertIn("1", volume.slots)

    def test_an_unconfirmed_key_is_removed_next_time(self):
        volume = Volume()
        self.add(volume)
        self.add(volume)
        self.assertEqual(sorted(volume.slots), ["0", "1", "2"])

    def test_without_the_tpm_the_current_key_is_needed(self):
        volume = Volume(fail=["--token-only"])
        with self.assertRaises(helper.Refused):
            self.add(volume)
        self.add(volume, current="letters")
        self.assertIn("2", volume.slots)
        self.assertFalse(os.path.exists(os.path.join(helper.RUN_DIR, "recovery-current.key")))

    def test_power_lost_before_the_letters_went(self):
        volume = Volume()
        volume.slots["2"] = {"type": "luks2"}
        volume.tokens["9"] = {"type": "oculus-recovery", "keyslots": ["2"]}
        os.makedirs(helper.SWAP_DIR)
        with open(os.path.join(helper.SWAP_DIR, "abcd"), "w") as handle:
            handle.write("2")
        self.assertEqual(helper.recovery_status("/dev/sda2", volume), {"letters": False, "words": True})
        self.assertNotIn("1", volume.slots)

    def test_a_letter_key_added_later_is_left_alone(self):
        volume = Volume()
        volume.slots["2"] = {"type": "luks2"}
        volume.tokens["9"] = {"type": "oculus-recovery", "keyslots": ["2"]}
        self.assertEqual(helper.recovery_status("/dev/sda2", volume), {"letters": True, "words": True})
        self.assertIn("1", volume.slots)


class Arguments(unittest.TestCase):
    def test_commands_never_read_the_helpers_input(self):
        reading, writing = os.pipe()
        saved = os.dup(0)
        os.dup2(reading, 0)
        try:
            # Would block on the open pipe if the command inherited it
            self.assertEqual(helper.run(["timeout", "5", "cat"]), "")
        finally:
            os.dup2(saved, 0)
            for descriptor in (saved, reading, writing):
                os.close(descriptor)

    def test_only_block_devices(self):
        with self.assertRaises((helper.Refused, OSError)):
            helper.block_device("/etc/passwd")

    def test_unknown_command(self):
        self.assertEqual(helper.main(["rm", "-rf"]), 2)

    def test_recovery_prefix_only_reaches_recovery_commands(self):
        for argv in (["recovery"], ["recovery", "erase", "/dev/sda"], ["recovery", "../erase", "/dev/sda"]):
            self.assertEqual(helper.main(argv), 2, argv)


if __name__ == "__main__":
    unittest.main()
