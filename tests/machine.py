# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
# SPDX-License-Identifier: GPL-3.0-or-later
"""A made-up computer as UDisks would describe it, for the model tests and the preview.

An NVMe system disk (EFI, /boot, a Btrfs OS volume holding a homed home), a data disk with free space and an
encrypted partition, a USB stick without a partition table and an empty card reader.

Run it to regenerate fixtures/machine.gvariant.
"""
import os

from gi.repository import GLib

ROOT = "/org/freedesktop/UDisks2"
BLOCKS = ROOT + "/block_devices/"
DRIVES = ROOT + "/drives/"
U = "org.freedesktop.UDisks2."
MIB = 1 << 20
GIB = 1 << 30
EFI = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
LINUX = "0fc63daf-8483-4772-8e79-3d69d8477de4"
ENCRYPTED = {"HintEncryptionType": GLib.Variant("s", "LUKS2")}


def bytestring(text):
    return GLib.Variant("ay", list(text.encode()) + [0])


def bytestrings(texts):
    return GLib.Variant("aay", [list(t.encode()) + [0] for t in texts])


def configuration(kinds):
    return GLib.Variant("a(sa{sv})", [(kind, {}) for kind in kinds])


def drive(model, size, **extra):
    values = dict(Vendor="", Model=model, Serial=model, Size=size, Removable=False, MediaRemovable=False,
                  MediaAvailable=True, Ejectable=False, CanPowerOff=False, Optical=False, ConnectionBus="",
                  RotationRate=0)
    values.update(extra)
    kinds = dict(Size="t", RotationRate="i")
    return {name: GLib.Variant(kinds.get(name, "b" if isinstance(v, bool) else "s"), v) for name, v in values.items()}


def block(device, size, drive_name="", usage="", fstype="", label="", uuid="", backing="", version="",
          kinds=()):
    return {
        "Device": bytestring("/dev/" + device),
        "PreferredDevice": bytestring("/dev/" + device),
        "Drive": GLib.Variant("o", DRIVES + drive_name if drive_name else "/"),
        "Size": GLib.Variant("t", size),
        "ReadOnly": GLib.Variant("b", False),
        "IdUsage": GLib.Variant("s", usage),
        "IdType": GLib.Variant("s", fstype),
        "IdVersion": GLib.Variant("s", version),
        "IdLabel": GLib.Variant("s", label),
        "IdUUID": GLib.Variant("s", uuid),
        "CryptoBackingDevice": GLib.Variant("o", BLOCKS + backing if backing else "/"),
        "Configuration": configuration(kinds),
    }


def partition(table, number, offset, size, kind=LINUX):
    return {
        "Number": GLib.Variant("u", number),
        "Offset": GLib.Variant("t", offset),
        "Size": GLib.Variant("t", size),
        "Type": GLib.Variant("s", kind),
        "Table": GLib.Variant("o", BLOCKS + table),
        "IsContainer": GLib.Variant("b", False),
        "IsContained": GLib.Variant("b", False),
    }


def filesystem(*mounts, size=0):
    return {"MountPoints": bytestrings(mounts), "Size": GLib.Variant("t", size)}


def table(kind="gpt"):
    return {"Type": GLib.Variant("s", kind)}


def objects():
    result = {
        DRIVES + "system": {U + "Drive": drive("Samsung SSD 990 PRO", 1000 * GIB),
                            U + "NVMe.Controller": {
                                "SmartUpdated": GLib.Variant("t", 1), "SmartTemperature": GLib.Variant("q", 311),
                                "SmartPowerOnHours": GLib.Variant("t", 2150),
                                "SmartCriticalWarning": GLib.Variant("as", []),
                                "SmartSelftestStatus": GLib.Variant("s", "success"),
                                "SmartSelftestPercentRemaining": GLib.Variant("i", -1)}},
        DRIVES + "data": {U + "Drive": drive("WDC Blue", 2000 * GIB, RotationRate=5400),
                          U + "Drive.Ata": {
                              "SmartSupported": GLib.Variant("b", True), "SmartEnabled": GLib.Variant("b", True),
                              "SmartUpdated": GLib.Variant("t", 1), "SmartFailing": GLib.Variant("b", False),
                              "SmartTemperature": GLib.Variant("d", 305.15),
                              "SmartPowerOnSeconds": GLib.Variant("t", 9000000),
                              "SmartNumBadSectors": GLib.Variant("x", 8),
                              "SmartNumAttributesFailing": GLib.Variant("i", 0),
                              "SmartSelftestStatus": GLib.Variant("s", "inprogress"),
                              "SmartSelftestPercentRemaining": GLib.Variant("i", 60)}},
        DRIVES + "stick": {U + "Drive": drive("SanDisk Ultra", 64 * GIB, Removable=True, MediaRemovable=True,
                                              Ejectable=True, CanPowerOff=True, ConnectionBus="usb")},
        DRIVES + "reader": {U + "Drive": drive("Card Reader", 0, MediaRemovable=True, MediaAvailable=False,
                                               ConnectionBus="usb")},
    }

    def add(name, **interfaces):
        result[BLOCKS + name] = {U + key.replace("_", "."): value for key, value in interfaces.items()}

    add("nvme0n1", Block=block("nvme0n1", 1000 * GIB, "system"), PartitionTable=table())
    add("nvme0n1p1", Block=block("nvme0n1p1", 512 * MIB, "system", "filesystem", "vfat", "EFI", "92AE-665C"),
        Partition=partition("nvme0n1", 1, MIB, 512 * MIB, EFI), Filesystem=filesystem())
    add("nvme0n1p2", Block=block("nvme0n1p2", GIB, "system", "filesystem", "ext4", "boot", "boot-uuid"),
        Partition=partition("nvme0n1", 2, 513 * MIB, GIB), Filesystem=filesystem("/boot", size=GIB))
    add("nvme0n1p3", Block=block("nvme0n1p3", 998 * GIB, "system", "filesystem", "btrfs", "oculus-root", "root"),
        Partition=partition("nvme0n1", 3, 1537 * MIB, 998 * GIB), Filesystem=filesystem("/sysroot", "/var"))
    add("loop0", Block=block("loop0", 700 * GIB, usage="crypto", fstype="crypto_LUKS", version="2", uuid="home-luks"),
        Loop={"BackingFile": bytestring("/var/home/sam.home")}, Encrypted=ENCRYPTED)
    add("dm_0", Block=block("dm-0", 700 * GIB, usage="filesystem", fstype="btrfs", label="sam", uuid="home",
                            backing="loop0"),
        Filesystem=filesystem("/var/home/sam"))

    add("sda", Block=block("sda", 2000 * GIB, "data"), PartitionTable=table())
    add("sda1", Block=block("sda1", 800 * GIB, "data", "filesystem", "btrfs", "Games", "games", kinds=("fstab",)),
        Partition=partition("sda", 1, MIB, 800 * GIB), Filesystem=filesystem("/var/mnt/Games"))
    add("sda2", Block=block("sda2", 500 * GIB, "data", "crypto", "crypto_LUKS", uuid="vault", version="2"),
        Partition=partition("sda", 2, MIB + 800 * GIB, 500 * GIB), Encrypted=ENCRYPTED)

    add("sdb", Block=block("sdb", 64 * GIB, "stick", "filesystem", "exfat", "PHOTOS", "photos"),
        Filesystem=filesystem())
    return result


def fixture_text():
    entries = objects()
    variant = GLib.Variant("a{oa{sa{sv}}}", entries)
    return variant.print_(True)


if __name__ == "__main__":
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "machine.gvariant")
    with open(path, "w") as handle:
        handle.write(fixture_text() + "\n")
