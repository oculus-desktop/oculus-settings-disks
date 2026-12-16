# Disks

The Disks page of System Settings on [Oculus Desktop](https://oculusdesktop.com): drives and partitions, mounting,
formatting, resizing, encryption, drive health and self-tests.

It talks to UDisks2 and systemd-homed. `helper/oculus-disks-helper` runs through `pkexec` for jobs that need several privileged steps, TPM unlock, in-place
encryption and self-encrypting drives. The system volume is encrypted at boot by the `47oculus-encrypt` dracut module
in `os-image`.

```bash
meson setup build --prefix=/usr
meson test -C build
tests/screenshots.sh build   # pictures against a made-up computer, headless
```

`tests/fake_udisks.py` serves that computer on a private bus. Never try the page's actions on a real disk you care
about; use a virtual machine.
