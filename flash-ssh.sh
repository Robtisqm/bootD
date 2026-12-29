#!/bin/sh
# Flash a boot.img to the tablet's BOOT partition over SSH (device must be
# running pmOS with /boot/p4note already populated).
#
# Usage: ./flash-ssh.sh [user@host] [image]
#   default: user@172.16.42.1 (USB RNDIS)  artifacts/boot-launcher.img
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)
TARGET=${1:-user@172.16.42.1}
IMG=${2:-$SRC/artifacts/boot-launcher.img}

[ -f "$IMG" ] || { echo "missing image: $IMG" >&2; exit 1; }
SIZE=$(stat -c%s "$IMG")
[ "$SIZE" -le 7864320 ] || { echo "image too big: $SIZE" >&2; exit 1; }

HASH=$(sha256sum "$IMG" | cut -d' ' -f1)
COUNT=$((SIZE / 1024))
echo "image:  $IMG ($SIZE bytes)"
echo "sha256: $HASH"

scp "$IMG" "$TARGET:/tmp/p4note-boot.img"
ssh "$TARGET" "set -e
  echo '$HASH  /tmp/p4note-boot.img' | sha256sum -c -
  sudo dd if=/tmp/p4note-boot.img of=/dev/mmcblk0p5 bs=1M conv=fsync status=none
  sync
  echo -n 'readback: '
  sudo dd if=/dev/mmcblk0p5 bs=1024 count=$COUNT status=none | sha256sum"
echo
echo "flashed. reboot to enter the launcher: ssh $TARGET 'sudo reboot'"
