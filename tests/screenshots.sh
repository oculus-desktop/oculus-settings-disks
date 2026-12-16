#!/bin/bash
# Pictures of the page against the fake computer, in a headless mutter on a private bus.
# Usage: tests/screenshots.sh OUTPUT_DIRECTORY (after meson compile -C build; run in the toolbox)
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(realpath -e "${1:?output directory}") || exit 1
XDG_RUNTIME_DIR=$(mktemp -d) || exit
export XDG_RUNTIME_DIR
trap 'rm -rf --one-file-system "$XDG_RUNTIME_DIR"' EXIT
# In a toolbox, the Oculus theme, icons and fonts are the host's
if [ -d /run/host/usr/share/icons/elementary ]; then
    export XDG_DATA_DIRS=/run/host/usr/share:/usr/share
fi
# The page's own icons, which are not installed here
export XDG_DATA_HOME="$XDG_RUNTIME_DIR/data"
mkdir -p "$XDG_DATA_HOME/icons/hicolor/scalable/devices"
cp "$(dirname "$0")"/../data/icons/*.svg "$XDG_DATA_HOME/icons/hicolor/scalable/devices/"
dbus-run-session -- bash -c '
    unset DISPLAY WAYLAND_DISPLAY
    mutter --headless --wayland --no-x11 --virtual-monitor 1280x900 --wayland-display=disks-test \
        >"$XDG_RUNTIME_DIR/mutter.log" 2>&1 &
    mutter_pid=$!
    for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/disks-test" ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY=disks-test GDK_BACKEND=wayland GTK_A11Y=none NO_AT_BRIDGE=1
    PYTHONPATH="$1" timeout 60 python3 "$1/fake_udisks.py" "$1/../build/disks-preview" "$2"
    status=$?
    kill $mutter_pid 2>/dev/null
    exit $status
' _ "$HERE" "$OUT"
