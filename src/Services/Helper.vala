/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Runs oculus-disks-helper as root for what UDisks cannot do. Secrets go on its standard input only. */
namespace Disks.Helper {
    private const string PENDING_DIR = "/var/lib/oculus-disks/pending";
    private const string RUN_DIR = "/run/oculus-disks";

    /* Set by the preview, so that trying the page never asks polkit anything */
    public bool disabled = false;
    /* What the preview answers instead, by command */
    public HashTable<string, string>? replies = null;

    public async Json.Object run (string[] arguments, string input = "") throws Error {
        if (disabled && replies != null && replies.contains (arguments[0])) {
            var canned = new Json.Parser ();
            canned.load_from_data (replies[arguments[0]]);
            return canned.get_root ().get_object ();
        }

        if (disabled) {
            throw new IOError.NOT_SUPPORTED ("The helper is turned off");
        }

        string[] argv = { "pkexec", HELPER_PATH };
        foreach (unowned var argument in arguments) {
            argv += argument;
        }

        var process = new Subprocess.newv (argv, STDIN_PIPE | STDOUT_PIPE | STDERR_PIPE);
        string? output;
        string? errors;
        yield process.communicate_utf8_async (input, null, out output, out errors);
        /* 126 is pkexec's status for a password prompt the user closed */
        if (process.get_if_exited () && process.get_exit_status () == 126) {
            throw new IOError.CANCELLED ("");
        }

        if (!process.get_successful ()) {
            throw new IOError.FAILED ((errors ?? "").strip ());
        }

        var parser = new Json.Parser ();
        parser.load_from_data (output);
        return parser.get_root ().get_object ();
    }

    public bool has_tpm () {
        return FileUtils.test ("/dev/tpmrm0", FileTest.EXISTS);
    }

    public bool encryption_pending (string uuid) {
        return uuid != "" && FileUtils.test (Path.build_filename (PENDING_DIR, uuid), FileTest.EXISTS);
    }

    /* 0 to 1 while an encryption is running, otherwise -1 */
    public double encryption_progress (string uuid) {
        string contents;
        try {
            FileUtils.get_contents (Path.build_filename (RUN_DIR, uuid + ".progress"), out contents);
        } catch (Error e) {
            return -1;
        }

        var lines = contents.strip ().split ("\n");
        if (lines.length == 0) {
            return -1;
        }

        try {
            var parser = new Json.Parser ();
            parser.load_from_data (lines[lines.length - 1]);
            var status = parser.get_root ().get_object ();
            var done = uint64.parse (status.get_string_member_with_default ("device_bytes", "0"));
            var total = uint64.parse (status.get_string_member_with_default ("device_size", "0"));
            return total > 0 ? (double) done / total : -1;
        } catch (Error e) {
            return -1;
        }
    }
}
