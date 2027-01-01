# bootD

bootD — меню выбора системы для Samsung Galaxy Note 10.1 (GT-N8000/N8010/N8012,
Exynos 4412) в стиле GRUB. Работает через `kexec`, раздел BOOT не
перезаписывается при переключении.

```
S-Boot  ->  BOOT: мини-ядро 7.1.1 + initramfs-меню
                     |
                     +-- kexec -> /boot/p4note/pmos-7.3.8  (основная, дефолт)
                     +-- kexec -> /boot/p4note/pmos-7.1.1  (запасная)
                     +-- PARAM reboot-mode -> S-Boot -> Recovery (LBA 98304)
                     +-- kexec -> любой Android boot.img из USERDATA
                     +-- Drop shell / SSH через RNDIS для отладки
```

## Пункты меню

- **Системы из `/boot/p4note/*`** — дефолт (`$STORE/default`) идёт первым;
  название пункта берётся из `<entry>/entry.cfg` (`title=...`), а если файла
  нет — показывается имя папки. Названия ОС в лаунчере не захардкожены,
  всё настраивается на карте как в GRUB.
- **Drop shell (RNDIS)** — поднимает USB RNDIS и dropbear, затем
  локальный shell на экране планшета.
- **Enable SSH (RNDIS)** — то же, но остаётся в меню; логин `root`
  (пароль root задаётся при сборке, см. `build.sh`), адрес
  `172.16.42.1`, клиент получает `172.16.42.2`.
- **Explore boot images...** — сканирует USERDATA (`mmcblk0p12`) и папки
  только при открытии, лимит 5 с на каталог. Показывает папки и образы
  с магией `ANDROID!`; образы грузятся как есть (DTB из заголовка v2,
  иначе из хвоста zImage, иначе ATAGS).
- **Recovery** — пишет в PARAM (mmcblk0p4) `PARAM_REBOOT_MODE=4`
  и ребутится; TWRP с LBA 98304 (8-МиБ окно recovery внутри p5) грузит сам S-Boot. Раздел не трогается.
- **Reboot** / **Power off** — обычная перезагрузка / выключение из меню.

Размер пункта системы считается по `zImage` + `initramfs.img` + `dtb`
и показывается справа. Индекс размеров и содержимое папок кэшируются
на `pmOS_boot`; после первого полного индекса пишется `index_needed=0`. В футере меню — батарея (`BAT 87%+`, драйвер MAX17042 в ядре лаунчера).

## Что внутри

```
artifacts/           (бинарники не входят в репозиторий, см. «Сборка»)
  boot-launcher.img    готовый образ для BOOT (собирается)
  zImage               ядро лаунчера (7.1.1, SMP=n, KEXEC=y, ATAGS-патчи)
  dtb                  devicetree p4note (от рабочего r33)
initramfs/
  init.sh              меню, recovery, explore, RNDIS/SSH
  rootfs/              busybox, kexec, keyread, dropbear, unudhcpd,
                       musl, модули configfs/libcomposite/u_ether/rndis
keyread/
  keyread.c            чтение кнопок из /dev/input/event*
  Makefile
build.sh               собрать boot-launcher.img (пароль root — ROOT_PASSWORD или запрос)
flash-ssh.sh           прошить по SSH (dd в /dev/mmcblk0p5)
flash-heimdall.sh      прошить из download mode
kernel-fragment.config обязательные опции ядра лаунчера
```

В публичном репозитории не хранятся `artifacts/{zImage,dtb,boot-launcher.img}` и приватный ключ `initramfs/rootfs/etc/dropbear/dropbear_ed25519_host_key`. Сгенерируйте ключ `dropbearkey -t ed25519 -f ...` перед сборкой.

## Сборка

```sh
./build.sh                            # спросит пароль root скрыто (дважды)
# для неинтерактивной сборки:
ROOT_PASSWORD='...' ./build.sh
```

При запуске `./build.sh` в терминале появляется `Set up password (root): `;
ввод не отображается, затем нужно повторить пароль. Пароль выбирает тот, кто
собирает образ. В `initramfs/rootfs/etc/shadow` лежит заглушка с заблокированным
root; `build.sh` подставляет SHA-512-хеш пароля только в собираемый образ.
Пароль в репозитории не хранится.

## Как это работает

1. S-Boot грузит обычный Android `boot.img` из раздела BOOT
   (раздел BOOT 64 МиБ по GPT, лимит S-Boot/PIT ≤7 864 320 Б; `kernel 0x40008000`, `ramdisk 0x41000000`,
   `second 0x40f00000`, `tags 0x40000100`, страница 2048).
   DTB дописан в конец zImage.
2. Запускается мини-ядро. Ему не нужны Wi-Fi/звук/камера — только
   дисплей, кнопки, kexec и USB для отладки.
3. `init.sh` перебирает известные разделы (ext2/ext4), монтирует read-only,
   ищет `/boot/p4note` или `/p4note`, собирает список папок, где есть
   `zImage` + `initramfs.img`.
4. Меню рисуется ANSI-цветами, кнопки читаются напрямую из
   `/dev/input/event*` (`keyread`): 115 = Vol+, 114 = Vol−, 116 = Power.
5. По Power вызывается
   `kexec -l zImage --dtb=... --initrd=... --command-line=...`,
   затем `kexec -e` — ядро подменяется в RAM. BOOT не меняется.
6. Таймер 15 с, дефолтный пункт берётся из `$STORE/default`. **Любое
   нажатие останавливает отсчёт** (как в GRUB); после остановки строка
   таймера просто очищается — надписей «countdown stopped / timer off» нет.
   Дальше выбор только кнопками, Power грузит выбранный пункт.
   Удерживание Vol± прокручивает список (keyread принимает автоповтор).

## Сборка

Нужны: `mkbootimg`, `cpio`, `gzip`, `python3`, ARM-ядро с опциями из
`kernel-fragment.config`.

```sh
# 1. ядро (пример — дерево r34/7.1.1):
cd <linux-source>
./scripts/config --disable SMP --enable KEXEC --enable KEXEC_CORE \
    --enable EXT4_FS --enable EXT2_FS --enable EXT4_USE_FOR_EXT2 \
    --enable INPUT_EVDEV --enable KEYBOARD_GPIO --enable ATAGS --enable ATAGS_PROC
make ARCH=arm LLVM=1 olddefconfig
make -j15 ARCH=arm LLVM=1 zImage

# 2. образ:
cd p4note-launcher
KERNEL=<linux-source>/arch/arm/boot/zImage \
DTB=artifacts/dtb ./build.sh
```

`build.sh` сам собирает cpio, пакует `boot.img` и патчит `second_addr`
(иначе S-Boot висит на логотипе). Лимит образа для старой раскладки — 7 864 320 Б
(лимит загрузки S-Boot/PIT). Если BOOT изменён через GPT-разметку на 64 МиБ,
`boot.img` можно выводить больше 63 МБ — в пределах 64-МиБ раздела p5.

## Прошивка

```sh
./flash-ssh.sh                 # планшет уже в pmOS, есть сеть
./flash-heimdall.sh            # планшет в download mode
```

Rollback: полный дамп BOOT лежит в `~/Desktop/p4note_rollback/`
(`boot-partition-*.img`, 8 МиБ) — залить тем же способом.

## Добавить систему в меню

Создать на `pmOS_boot` папку, например `/boot/p4note/arch`:

```
/boot/p4note/arch/zImage
/boot/p4note/arch/initramfs.img
/boot/p4note/arch/dtb              (или exynos4412-p4note-n8010.dtb)
/boot/p4note/arch/cmdline          (одна строка, напр. console=tty1 ...)
/boot/p4note/arch/entry.cfg        (необязательно: title=Arch Linux ARM)
```

Пункт появится в меню автоматически. Без `entry.cfg` он называется именем
папки; заголовок задаётся строкой `title=...` в `entry.cfg`.

## Отладка по USB

В меню выбрать `Drop shell (RNDIS)` или `Enable SSH (RNDIS)`:

```sh
ssh root@172.16.42.1      # пароль root задан при сборке образа
```

Планшет поднимает `usb0` = `172.16.42.1/24` и DHCP `unudhcpd`
(клиент `172.16.42.2`). В шелле доступны busybox, mount, insmod, dmesg.
Логи: `/run/rndis.log`, `/run/dropbear.log`, `/run/launcher.log`.
Модули USB-гаджета грузятся из initramfs, версия ядра должна совпадать
(`7.1.1-postmarketos-exynos4`).

## CLI `boot` в Drop shell / SSH

В отладочной оболочке (Drop shell / Enable SSH) доступна команда `boot`:

```sh
boot                          # список пунктов: имена, пути, cmdline, модель DTB
boot -v pmos-7.3.8            # подробная инфа по записи (или по .img)
boot /mnt/boot/p4note/arch    # загрузка записи по пути
boot mmcblk1p2:/boot/p4note/pmos-7.1.1
boot /ud/media/0/boot_lineage21.img
boot recovery                 # PARAM/S-Boot handoff в TWRP, как пункт меню
boot <цель> -c "console=tty1 ..."   # свой cmdline вместо файла/заголовка
```

## Диагностика

- **«No boot entries found»** — ядро лаунчера без встроенного ext2/ext4
  (`CONFIG_EXT4_FS=m` вместо `=y`), либо нет папок с `zImage`+`initramfs.img`.
- **Кнопки не работают** — в ядре нет `CONFIG_INPUT_EVDEV=y` /
  `CONFIG_KEYBOARD_GPIO=y`.
- **Висит на логотипе Samsung** — неверный `second_addr` в заголовке
  boot.img (должен быть `0x40f00000`) или повреждён DTB.
- **`kexec load failed`** — ядро лаунчера собрано с `SMP=y`; на ARM32
  нужен `SMP=n` (нет `cpu_kill` для exynos) либо патч cpu_kill.
- **Recovery не стартует** — не совпал magic `0xCAFE0003` в PARAM env
  (последний 1 МиБ раздела); лаунчер в этом случае ничего не пишет. S-Boot читает recovery с LBA 98304 (8-МиБ окно внутри p5, начало на 8 МиБ от BOOT), а не из p6; образ recovery должен влезать в эти 8 МиБ.
- **Android `.img` из Explore не стартует** — нужно ядро лаунчера с патчами
  `machine_kexec` (mach 3765 для ATAGS) и `setup.c` (S-Boot ATAGS в
  `/proc/atags`).
- **RNDIS не появился** — смотреть `/run/rndis.log`; обычно не совпала
  vermagic модулей или порт в host-режиме (нет UDC).
- **Упала загруженная система** — питание, снова меню; BOOT не пострадал.

## Проверено

- pmOS 7.1.1 и pmOS 7.3.8 через kexec: обе стартуют, Phosh/тач/звук/RNDIS
  поднимаются; на 7.3.8 активен по умолчанию (`$STORE/default`).
- Кнопки Vol+/Vol−/Power, остановка таймера, English UI, тема GRUB-стиля.
- Recovery через PARAM проверен на железе (S-Boot сам грузит TWRP с LBA 98304).
- **2026-12-15**: переразметка GPT из USERDATA (RECOVERY 64 МиБ, CACHE 800 МиБ, USERDATA −112 МиБ и отформатирован начисто по решению владельца); планшет ребутнут и работает (pmOS на новой GPT). Store лаунчера на USERDATA стёрт — первый Explore переиндексирует, флаг debug-ssh и копия образа в `/ud` пропали (образ лежит на ПК и в stage `userdata.img` на SD, md5 `3f4a5e4e…`). Вход в Recovery через меню после переразметки ещё не перепроверен.
  Разбор заголовков boot.img v0/v1/v2 и DTB из хвоста zImage — на реальных образах.
- Dropbear и unudhcpd проверены под qemu (пароль root из сборки, musl-линковка).
- Arch-образ через Explore грузится на железе (DTB из хвоста zImage, zend-оффсет); CLI `boot` проверен в лаунчер-шелле.
- Android `.img` через Explore — чёрный экран даже с диагностическим `console=tty1 loglevel=7` (текущий образ `65102f52…`); причина уточняется (S-Boot cmdline/ATAGS).
- Образ 1.25A: 7 004 160 Б, sha256 `65102f52…` (лимит 7 864 320 Б). **Прошит на устройство,
  readback BOOT совпал; в лаунчер заходили по SSH, CLI `boot` отработал, батарея в sysfs видна.**
- **Guard-копия на планшете (`/boot/p4note-launcher.img`) — 1.25A (`65102f52…`)**,
  обновлена 2026-12-17; после `boot-deploy` readback BOOT совпал с ней.
  `boot-guard/p4note-boot-deploy` после boot-deploy перезаписывает BOOT этим файлом,
  поэтому при выпуске новой версии лаунчера обновлять BOOT и guard-копию вместе.

## Журнал

- **1.26C** — проект переименован в **bootD** (заголовок `[beta] bootD`).
  Новый интерфейс по макету `p4note-ui.json`: фон `#241f31`, оранжевая
  шапка `#ff7800` с версией справа, белый текст, голубой акцент
  `#4dd6ff`, светлая подсветка выбранного пункта, таймер 10 с
  («The selected entry will be booted in N s.»), подсказка кнопок
  «Vol+ / Vol-  select     Power  open / boot», внизу устройство/путь,
  батарея и `Last boot OK`. Цвета: 16-цветный ANSI + переопределение
  палитры через `OSC P` (fbcon не понимает 256-цветные SGR).
  На широком экране (182 колонки) интерфейс занимает левую половину:
  меню, под ним карточка выбранного пункта (`path`, `kernel`,
  `initramfs`, `dtb`, `size`, `cmdline`). В правом верхнем углу —
  логотип-картинка `bootD` (`usr/share/bootD-logo.ppm`, рисуется
  `fbsplash`). `ui-editor.html` — редактор макета.
  Названия пунктов меню вынесены на карты: `entry.cfg` (`title=...`);
  захардкоженные `pmos-*`/`arch*` из `init.sh` убраны, DTB ищется как
  `dtb` или любой `*.dtb`, модули RNDIS грузятся из
  `/lib/modules/$(uname -r)`, `loglevel=7` не дописывается,
  `pmos-stock` из меню убран (файлы в `.backup`).
- **1.25B** — исправлены подписи Recovery (LBA 98304 вместо p6), пункт
  `pmos-stock` подписан как `postmarketOS 7.3.8 stock`; ядро/initramfs
  не менялись.
- **1.25A** — дефолт 7.3.8 первым пунктом, размер в меню, Recovery из p6
  через PARAM + reboot в S-Boot, Explore/индекс USERDATA с лимитом 5 с и папками,
  Drop shell и Enable SSH через RNDIS внутри initramfs.
- **1.2** — убрана серая надпись после остановки таймера: строка таймера
  очищается, на экране не остаётся «countdown stopped / timer off».
- **1.1** — таймаут 15 с, дефолт из `$STORE/default`, счётчик без
  перерисовки, маркеры `pending`/`last-ok`.
- **1.0** — первое меню: GRUB-стиль, kexec, чтение кнопок.
