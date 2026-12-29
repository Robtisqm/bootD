# Third-party components

`initramfs/rootfs/` contains binary runtime files (busybox, kexec-tools, dropbear,
musl libs, configfs/composite modules) taken from postmarketOS/Alpine packages.
They keep their respective upstream licenses (BusyBox: GPL-2.0, Dropbear: MIT-like,
musl: MIT, Linux modules: GPL-2.0). The launcher's own scripts and sources are
GPL-2.0-or-later (see `LICENSE`).
