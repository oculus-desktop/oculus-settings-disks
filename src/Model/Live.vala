/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Whether this is the installation medium, where changes to the running system are thrown away at restart */
namespace Disks.Live {
    public static bool command_line_is_live (string command_line) {
        foreach (unowned var word in command_line.strip ().split (" ")) {
            if (word == "rd.live.image" || word == "rd.live.image=1") {
                return true;
            }
        }

        return false;
    }

    /* True on a computer with no charger to speak of, or with one plugged in */
    public static bool on_mains_power () {
        var found = false;
        try {
            var directory = Dir.open ("/sys/class/power_supply");
            unowned string? name;
            while ((name = directory.read_name ()) != null) {
                var supply = Path.build_filename ("/sys/class/power_supply", name);
                string type, online;
                FileUtils.get_contents (Path.build_filename (supply, "type"), out type);
                if (type.strip () == "Mains") {
                    found = true;
                    FileUtils.get_contents (Path.build_filename (supply, "online"), out online);
                    if (online.strip () == "1") {
                        return true;
                    }
                }
            }
        } catch (Error e) {
            debug ("Power supplies unknown: %s", e.message);
        }

        return !found;
    }

    public static bool active () {
        /* For tests and screenshots */
        var forced = Environment.get_variable ("OCULUS_DISKS_LIVE");
        if (forced != null) {
            return forced == "1";
        }

        string command_line;
        try {
            FileUtils.get_contents ("/proc/cmdline", out command_line);
        } catch (Error e) {
            return false;
        }

        return command_line_is_live (command_line);
    }
}
