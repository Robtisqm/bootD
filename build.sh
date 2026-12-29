#!/bin/sh
# Build the p4note launcher boot.img.
#
# Inputs (override with env vars):
#   KERNEL  path to the launcher kernel zImage   (default: artifacts/zImage)
#   DTB     path to the device tree blob         (default: artifacts/dtb)
#   OUT     output boot.img                      (default: artifacts/boot-launcher.img)
#
# The launcher kernel must be built with the options from kernel-fragment.config:
# SMP=n (kexec on ARM needs no cpu_kill), KEXEC=y, ext2/ext4 and input drivers
# built-in. The target systems are plain directories on the boot partition:
#   /boot/p4note/<name>/{zImage,dtb,initramfs.img,cmdline}
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)
KERNEL=${KERNEL:-$SRC/artifacts/zImage}
DTB=${DTB:-$SRC/artifacts/dtb}
OUT=${OUT:-$SRC/artifacts/boot-launcher.img}

for f in "$KERNEL" "$DTB" "$SRC/initramfs/init.sh"; do
    [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
done

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

cp -a "$SRC/initramfs/rootfs" "$WORK/root"
cp "$SRC/initramfs/init.sh" "$WORK/root/init"
chmod 755 "$WORK/root/init"

( cd "$WORK/root" && find . -print0 | cpio --null -o -H newc 2>/dev/null | gzip -9 ) \
    > "$WORK/ramdisk"

cat "$KERNEL" "$DTB" > "$WORK/kernel"

# Layout required by Samsung S-Boot (see deviceinfo for samsung-p4note):
#   base 0x40000000, kernel 0x40008000, ramdisk 0x41000000,
#   second 0x40f00000, tags 0x40000100, page 2048.
mkbootimg \
    --kernel "$WORK/kernel" \
    --ramdisk "$WORK/ramdisk" \
    --base 0x40000000 \
    --kernel_offset 0x00008000 \
    --ramdisk_offset 0x01000000 \
    --second_offset 0x00f00000 \
    --tags_offset 0x00000100 \
    --pagesize 2048 \
    --cmdline "console=tty1" \
    -o "$WORK/boot.img"

# mkbootimg only writes second_addr when --second is given; S-Boot wants
# 0x40f00000 even with an empty second stage, so patch the header field.
python3 - "$WORK/boot.img" "$OUT" <<'PY'
import struct, sys, hashlib
src, dst = sys.argv[1], sys.argv[2]
d = bytearray(open(src, 'rb').read())
struct.pack_into('<I', d, 0x1c, 0x40f00000)
open(dst, 'wb').write(d)
size = len(d)
print("image: %s" % dst)
print("size:  %d bytes (limit 7864320)" % size)
print("sha256: %s" % hashlib.sha256(d).hexdigest())
if size > 7864320:
    sys.exit("image does not fit the p4note S-Boot limit")
PY
