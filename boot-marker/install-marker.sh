#!/bin/sh
# Install the p4note boot marker service on the running system (pmOS rootfs).
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)

install -Dm755 "$SRC/p4note-boot-ok" /usr/local/bin/p4note-boot-ok
install -Dm644 "$SRC/p4note-boot-ok.service" /etc/systemd/system/p4note-boot-ok.service
systemctl daemon-reload
systemctl enable p4note-boot-ok.service

echo "installed p4note-boot-ok.service"
