#!/bin/sh
# Install the BOOT guard on the device. Run as root.
#
# What it does:
#   1. keeps a copy of the launcher at /boot/p4note-launcher.img
#   2. replaces /usr/bin/boot-deploy with a wrapper that runs the real
#      boot-deploy and then restores the launcher to /dev/mmcblk0p5
#   3. installs a boot-time check that reinstalls the wrapper if a package
#      upgrade replaced it
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)
IMG=${1:-$SRC/../artifacts/boot-launcher.img}

[ -f "$IMG" ] || { echo "missing launcher image: $IMG" >&2; exit 1; }

install -Dm644 "$IMG" /boot/p4note-launcher.img
install -Dm755 "$SRC/p4note-boot-deploy" \
    /usr/local/share/p4note-boot-guard/p4note-boot-deploy

if [ ! -e /usr/bin/boot-deploy.real ]; then
    cp -a /usr/bin/boot-deploy /usr/bin/boot-deploy.real
fi
install -Dm755 "$SRC/p4note-boot-deploy" /usr/bin/boot-deploy

install -Dm755 "$SRC/p4note-boot-guard-check" \
    /usr/local/bin/p4note-boot-guard-check
install -Dm644 "$SRC/p4note-boot-guard.service" \
    /etc/systemd/system/p4note-boot-guard.service
systemctl daemon-reload
systemctl enable p4note-boot-guard.service

echo "guard installed"
echo "  launcher copy: /boot/p4note-launcher.img"
echo "  real tool:     /usr/bin/boot-deploy.real"
echo "  wrapper:       /usr/bin/boot-deploy"
echo
echo "When you flash a new launcher, refresh the copy:"
echo "  install -m644 <new.img> /boot/p4note-launcher.img"
