#!/bin/sh
# Flash a boot.img to the BOOT partition from download mode using heimdall.
# The tablet must be in download mode (Vol Down + Home + Power, then Vol Up).
#
# Usage: ./flash-heimdall.sh [image]
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)
IMG=${1:-$SRC/artifacts/boot-launcher.img}

[ -f "$IMG" ] || { echo "missing image: $IMG" >&2; exit 1; }
SIZE=$(stat -c%s "$IMG")
[ "$SIZE" -le 7864320 ] || { echo "image too big: $SIZE" >&2; exit 1; }

echo "image:  $IMG ($SIZE bytes)"
echo "sha256: $(sha256sum "$IMG" | cut -d' ' -f1)"

sudo heimdall detect
sudo heimdall flash --BOOT "$IMG"
