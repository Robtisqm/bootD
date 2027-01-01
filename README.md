# bootD

bootD — GRUB-style kexec boot menu for the Samsung Galaxy Note 10.1 (GT-N8000/N8010,
Exynos 4412). S-Boot boots a minimal 7.1.1 kernel + initramfs from the BOOT
partition; the menu then kexecs into any system stored on `/boot/p4note/<name>/`
(zImage + dtb + initramfs + cmdline) without touching the BOOT partition.

Features:

- entries from `/boot/p4note` or `/p4note` (default from `$STORE/default`, per-entry title from `entry.cfg`);
- Recovery via PARAM reboot-mode (S-Boot loads TWRP from LBA 98304);
- Explore boot images on USERDATA (`ANDROID!` magic, DTB from header v2 / zImage tail / ATAGS);
- Drop shell / Enable SSH over RNDIS (dropbear + unudhcpd) for debugging;
- boot-guard and boot-ok marker services to restore/protect the launcher;
- battery indication in the footer (MAX17042);
- 256-colour bootD UI (orange header, 10 s countdown, selected-row highlight).

## Repository layout

- `initramfs/init.sh` — menu logic, CLI `boot`, RNDIS/SSH, Explore
- `initramfs/rootfs/` — initramfs runtime tree (busybox/dropbear/kexec; see THIRD_PARTY_NOTICES.md)
- `keyread/` — evdev key reader
- `boot-guard/`, `boot-marker/` — protection and boot-result units
- `build.sh` — builds `boot-launcher.img` (requires mkbootimg, cpio, gzip, openssl, python3, ARM kernel + DTB);
  prompts `Set up password (root): ` (hidden, twice; or `ROOT_PASSWORD` for non-interactive builds)
  for Drop shell/SSH, never stored in the repo
- `flash-ssh.sh`, `flash-heimdall.sh` — flashing helpers
- `kernel-fragment.config` — required launcher kernel options

`artifacts/{zImage,dtb,boot-launcher.img}` and the Dropbear host key are not
committed (build outputs / private key). See `README_RU.md` for build details.

## License

GPL-2.0-or-later — see `LICENSE` and `THIRD_PARTY_NOTICES.md`.
