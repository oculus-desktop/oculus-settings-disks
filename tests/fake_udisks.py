#!/usr/bin/python3
# SPDX-FileCopyrightText: 2026 Oculus Desktop Project
# SPDX-License-Identifier: GPL-3.0-or-later
"""Serves the computer of machine.py as UDisks on a private bus, then runs a command against it.

Usage: dbus-run-session -- fake_udisks.py COMMAND…
The session bus stands in for the system bus, so nothing here can reach the real disks or polkit.
"""
import os
import subprocess
import sys
import time

import dbus

from machine import ROOT, U, objects

NAME = "org.freedesktop.UDisks2"


def plain(variant):
    """A GLib.Variant as the dbus-python value of the same type"""
    kind = variant.get_type_string()
    simple = {"s": dbus.String, "o": dbus.ObjectPath, "b": dbus.Boolean, "t": dbus.UInt64, "u": dbus.UInt32,
              "i": dbus.Int32, "x": dbus.Int64, "q": dbus.UInt16, "d": dbus.Double}
    if kind in simple:
        return simple[kind](variant.unpack())
    if kind == "ay":
        return dbus.Array([dbus.Byte(b) for b in variant.unpack()], signature="y")
    if kind == "aay":
        return dbus.Array([plain_bytes(item) for item in variant.unpack()], signature="ay")
    if kind == "as":
        return dbus.Array(variant.unpack(), signature="s")
    return dbus.Array([dbus.Struct((dbus.String(k), dbus.Dictionary({}, signature="sv"))) for k, _ in variant.unpack()],
                      signature="(sa{sv})")


def plain_bytes(values):
    return dbus.Array([dbus.Byte(b) for b in values], signature="y")


def main():
    address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    environment = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address)
    server = subprocess.Popen([sys.executable, "-m", "dbusmock", "--session", "-m", NAME, ROOT,
                               "org.freedesktop.DBus.ObjectManager"], stdout=subprocess.DEVNULL)
    try:
        bus = dbus.SessionBus()
        for _ in range(100):
            if bus.name_has_owner(NAME):
                break
            time.sleep(0.05)
        mock = dbus.Interface(bus.get_object(NAME, ROOT), "org.freedesktop.DBus.Mock")

        mock.AddObject(ROOT + "/Manager", U + "Manager", {}, [
            ("CanFormat", "s", "(bs)", 'ret = (True, "")'),
            ("CanResize", "s", "(bts)",
             'ret = (True, {"btrfs": 24, "ext4": 22, "xfs": 20, "ntfs": 6}.get(args[0], 0), "")'),
        ])
        for path, interfaces in objects().items():
            names = list(interfaces)
            mock.AddObject(path, names[0], {k: plain(v) for k, v in interfaces[names[0]].items()}, [])
            obj = dbus.Interface(bus.get_object(NAME, path), "org.freedesktop.DBus.Mock")
            for name in names[1:]:
                obj.AddProperties(name, dbus.Dictionary({k: plain(v) for k, v in interfaces[name].items()},
                                                        signature="sv"))

        return subprocess.run(sys.argv[1:], env=environment).returncode
    finally:
        server.terminate()


if __name__ == "__main__":
    sys.exit(main())
