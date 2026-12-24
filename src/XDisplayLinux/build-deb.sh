#!/bin/sh
set -eu
cd "$(dirname "$0")"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
chmod 755 "$root"
install -Dm644 control "$root/DEBIAN/control"
if [ -n "${1:-}" ]; then
    dpkg --validate-version "$1"
    sed -i "s/^Version:.*/Version: $1/" "$root/DEBIAN/control"
fi
install -Dm755 xdisplay "$root/usr/bin/xdisplay"
install -Dm644 xdisplay.desktop "$root/usr/share/applications/xdisplay.desktop"
install -Dm644 -t "$root/usr/share/xdisplay" main.py controller.py displays.py \
    desktop.py views.py virtual.py runtime.py proximity.py wire.py remote.py ble.py
mkdir -p ../../dist
dpkg-deb --root-owner-group --build "$root" ../../dist/xdisplay-linux.deb
