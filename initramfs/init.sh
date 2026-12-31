#!/bin/busybox sh
# bootD 1.26C boot launcher.
#
# S-Boot loads this kernel + initramfs from BOOT (mmcblk0p5).  The menu can:
#   - kexec a normal system from /boot/p4note or /p4note
#   - ask S-Boot (PARAM reboot mode) to load TWRP from LBA 98304 (8 MiB window in p5)
#   - scan USERDATA (mmcblk0p12) for Android boot images (ANDROID!)
#   - bring up USB RNDIS and dropbear for a debug shell
#
# The normal main menu must stay fast: USERDATA is never scanned at boot.
# Scans happen only after "Explore boot images" is opened, are limited to
# 5 seconds per directory and are cached in the store.

export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
mkdir -p /tmp /run /mnt /ud /dev/pts /run/modules
mount -t tmpfs tmpfs /run 2>/dev/null
mount -t devpts devpts /dev/pts 2>/dev/null
[ -e /dev/ptmx ] || ln -s pts/ptmx /dev/ptmx 2>/dev/null

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
fi

LOG=/run/launcher.log
: > "$LOG"
log() { echo "$*" >> "$LOG"; }

ESC=$(printf '\033')
# Theme from the UI mockup (p4note-ui.json).  The fbcon console only knows
# the 16 ANSI colours, so remap a few palette entries to the exact RGB values
# (Linux console OSC P) and use plain 16-colour SGR codes everywhere.
set_palette() {
    printf '%s]P0241f31' "$ESC"   # 0: background #241f31
    printf '%s]P1e01b24' "$ESC"   # 1: warning    #e01b24
    printf '%s]P3ff7800' "$ESC"   # 3: title bg   #ff7800
    printf '%s]P64dd6ff' "$ESC"   # 6: accent     #4dd6ff
    printf '%s]P7e8ecf5' "$ESC"   # 7: selection  #e8ecf5
    printf '%s]P88a93a8' "$ESC"   # 8: hint       #8a93a8
    printf '%s]Pfffffff' "$ESC"   # 15: text      #ffffff
}
set_palette

RESET="${ESC}[0;40;97m"
BG="${ESC}[40m"
FG="${ESC}[97m"
TITLE="${ESC}[1;43;97m"
SEL="${ESC}[47;30m"
HINT="${ESC}[37m"
ACCENT="${ESC}[33m"
WARN="${ESC}[31m"

VERSION="1.26C"
TITLE_TEXT="[beta] bootD"
HINT_TEXT="Vol+ / Vol-  select     Power  open / boot"
COLS=$(stty size 2>/dev/null | awk '{print $2}')
case "$COLS" in ''|*[!0-9]*) COLS=80 ;; esac
[ "$COLS" -ge 40 ] || COLS=80
# UI panel is half the screen width and centred horizontally
WIDTH=$((COLS / 2))
[ "$WIDTH" -ge 60 ] || WIDTH=60
[ "$WIDTH" -le $((COLS - 1)) ] || WIDTH=$((COLS - 1))
MARGIN=0
PAD=""
RULE=$(printf "%${WIDTH}s" '' | tr ' ' '-')

clear() { printf '%s%s\033[2J\033[H' "$BG" "$FG"; }
hide_cursor() { printf '%s\033[?25l' "$ESC"; }
show_cursor() { printf '%s\033[?25h' "$ESC"; }
rule() { printf '%s%s%s%s\n' "$PAD" "$HINT" "$RULE" "$RESET"; }

draw_header() {
    _left=" $TITLE_TEXT"
    _right=""
    [ "$SHOW_VERSION" = 1 ] && _right="$VERSION "
    _pad=$((WIDTH - ${#_left} - ${#_right}))
    [ "$_pad" -lt 0 ] && _pad=0
    printf '%s%s%s%*s%s%s\n' "$PAD" "$TITLE" "$_left" "$_pad" "" "$_right" "$RESET"
}

DEFAULT_TIMEOUT=10
SELECTED=1
REMAINING=$DEFAULT_TIMEOUT
ARMED=1
COUNTDOWN_ROW=0
MENU_N=0
SHOW_VERSION=1

STORE=""
STORE_DEV=""
DEFAULT_NAME=""
INDEX_NEEDED=0
ENTRIES=""

UDATA_ROOT=""
EX_N=0
EX_TIMEOUT=0
RNDIS_IFACE=""

DEVICES="
/dev/mmcblk2p1
/dev/mmcblk2p2
/dev/sda2
/dev/sda1
/dev/mmcblk1p1
/dev/mmcblk1p2
/dev/mmcblk0p1
/dev/mmcblk0p2
"

store_rw() {
    [ -n "$STORE" ] || return 1
    mount -o remount,rw /mnt 2>/dev/null && return 0
    mount -o remount,rw "$STORE_DEV" /mnt 2>/dev/null
}

store_ro() {
    [ -n "$STORE" ] || return 1
    sync
    mount -o remount,ro /mnt 2>/dev/null
}

find_store() {
    STORE=""
    STORE_DEV=""
    for dev in $DEVICES; do
        [ -b "$dev" ] || continue
        if ! mount -o ro "$dev" /mnt 2>/dev/null; then
            mount "$dev" /mnt 2>/dev/null || continue
        fi
        for base in /mnt/boot/p4note /mnt/p4note; do
            if [ -d "$base" ]; then
                STORE="$base"
                STORE_DEV="$dev"
                return 0
            fi
        done
        umount /mnt 2>/dev/null
    done
    return 1
}

collect_entries() {
    ENTRIES=""
    [ -n "$STORE" ] || return 0
    for d in "$STORE"/*; do
        [ -d "$d" ] || continue
        [ -f "$d/zImage" ] || continue
        [ -f "$d/initramfs.img" ] || continue
        ENTRIES="$ENTRIES $d"
    done
}

read_default_entry() {
    DEFAULT_NAME=""
    if [ -n "$STORE" ] && [ -f "$STORE/default" ]; then
        DEFAULT_NAME=$(head -n1 "$STORE/default" 2>/dev/null | tr -d ' \r\n')
    fi
    if [ -z "$DEFAULT_NAME" ] && [ -n "$ENTRIES" ]; then
        set -- $ENTRIES
        DEFAULT_NAME=$(basename "$1")
    fi
    [ -n "$DEFAULT_NAME" ] && log "default entry: $DEFAULT_NAME"
}

entry_title() {
    dir="$1"
    name=$(basename "$dir")
    # Entry settings live on the card, GRUB-style: title=... in entry.cfg.
    # Without a config the directory name is shown as-is.
    if [ -f "$dir/entry.cfg" ]; then
        t=$(sed -n 's/^[[:space:]]*title[[:space:]]*=[[:space:]]*//p' "$dir/entry.cfg" 2>/dev/null | head -n1 | tr -d '\r')
        t=${t#\"}
        t=${t%\"}
        [ -n "$t" ] && { echo "$t"; return 0; }
    fi
    echo "$name"
}

dtb_model() {
    [ -f "$1" ] || return 0
    strings "$1" 2>/dev/null | grep -m1 -i -o "Samsung Galaxy.*" | cut -c1-60
}

battery_info() {
    for d in /sys/class/power_supply/*/capacity; do
        [ -e "$d" ] || continue
        cap=$(cat "$d" 2>/dev/null)
        case "$cap" in *[!0-9]*|'') continue ;; esac
        case "$(cat "${d%/capacity}/status" 2>/dev/null)" in
            Charging|Full) echo "BAT ${cap}%+" ;;
            *) echo "BAT ${cap}%" ;;
        esac
        return 0
    done
}

entry_dtb() {
    dir="$1"
    if [ -f "$dir/dtb" ]; then
        echo "$dir/dtb"
        return 0
    fi
    for f in "$dir"/*.dtb; do
        [ -f "$f" ] || continue
        echo "$f"
        return 0
    done
}

entry_size() {
    dir="$1"
    size=0
    for f in "$dir/zImage" "$dir/initramfs.img" "$(entry_dtb "$dir")"; do
        [ -f "$f" ] || continue
        s=$(stat -c %s "$f" 2>/dev/null) || s=0
        size=$((size + s))
    done
    echo "$size"
}

fmt_size() {
    size=${1:-0}
    if [ "$size" -le 0 ]; then
        echo "-"
    elif [ "$size" -ge 1048576 ]; then
        mb=$((size / 1048576))
        tenth=$(((size % 1048576) / 104858))
        echo "${mb}.${tenth} MB"
    else
        echo "$((size / 1024)) KB"
    fi
}

entry_index_lookup() {
    name="$1"
    mt="$2"
    [ -n "$STORE" ] && [ -f "$STORE/.entry-index" ] || return 1
    while IFS='|' read -r n s m; do
        if [ "$n" = "$name" ] && [ "$m" = "$mt" ]; then
            echo "$s"
            return 0
        fi
    done < "$STORE/.entry-index"
    return 1
}

entry_size_cached() {
    dir="$1"
    name=$(basename "$dir")
    mt=$(stat -c %Y "$dir" 2>/dev/null || echo 0)
    if [ "$INDEX_NEEDED" != 1 ]; then
        size=$(entry_index_lookup "$name" "$mt") && { echo "$size"; return 0; }
    fi
    entry_size "$dir"
}

update_entry_index() {
    [ -n "$STORE" ] || return 0
    : > /run/entry-index.new
    for d in $ENTRIES; do
        name=$(basename "$d")
        mt=$(stat -c %Y "$d" 2>/dev/null || echo 0)
        size=$(entry_size_cached "$d")
        echo "$name|$size|$mt" >> /run/entry-index.new
    done
    if [ ! -f "$STORE/.entry-index" ] || [ "$INDEX_NEEDED" = 1 ] ||
            ! cmp -s /run/entry-index.new "$STORE/.entry-index"; then
        if store_rw; then
            cp /run/entry-index.new "$STORE/.entry-index" 2>/dev/null
            echo 0 > "$STORE/index_needed"
            store_ro
        fi
    fi
}

menu_field() {
    sed -n "${2}p" "$1" 2>/dev/null
}

add_fixed_menu() {
    echo "$1" >> /run/menu.kind
    echo "" >> /run/menu.path
    echo "$2" >> /run/menu.title
    echo "${3:-}" >> /run/menu.size
    echo "" >> /run/menu.note
}

add_os_menu() {
    d="$1"
    name=$(basename "$d")
    echo "os" >> /run/menu.kind
    echo "$d" >> /run/menu.path
    echo "$(entry_title "$d")" >> /run/menu.title
    echo "$(fmt_size "$(entry_size_cached "$d")")" >> /run/menu.size
    echo "" >> /run/menu.note
}

build_menu() {
    : > /run/menu.kind
    : > /run/menu.path
    : > /run/menu.title
    : > /run/menu.size
    : > /run/menu.note

    # The saved default goes first; this also makes the first entry the one
    # selected by the countdown.
    for d in $ENTRIES; do
        [ "$(basename "$d")" = "$DEFAULT_NAME" ] && add_os_menu "$d"
    done
    for d in $ENTRIES; do
        [ "$(basename "$d")" = "$DEFAULT_NAME" ] || add_os_menu "$d"
    done

    add_fixed_menu shell "Drop shell (RNDIS)"
    add_fixed_menu ssh "Enable SSH (RNDIS)"
    add_fixed_menu explore "Explore boot images..."
    add_fixed_menu recovery "Recovery" "LBA 98304"
    add_fixed_menu reboot "Reboot"
    add_fixed_menu poweroff "Power off"
    add_fixed_menu wipe "Wipe Dalvik/ART cache"

    MENU_N=$(wc -l < /run/menu.kind | tr -d ' ')
    # The default entry was added first above, so item 1 stays selected.
    SELECTED=1
    [ "$SELECTED" -gt "$MENU_N" ] && SELECTED=$MENU_N
    log "menu entries: $MENU_N, selected: $SELECTED"
}

boot_status_line() {
    if [ -n "$STORE" ] && [ -s "$STORE/pending" ]; then
        name=$(head -n1 "$STORE/pending" 2>/dev/null)
        printf '%s %sLast boot did not finish:%s %s\n' "$PAD" "$WARN" "$RESET" "$name"
    elif [ -n "$STORE" ] && [ -s "$STORE/last-ok" ]; then
        info=$(head -n1 "$STORE/last-ok" 2>/dev/null)
        printf '%s %sLast boot OK:%s %s\n' "$PAD" "$HINT" "$RESET" "$info"
    else
        printf '%s\n' "$PAD"
    fi
}

countdown_line() {
    [ "$COUNTDOWN_ROW" -gt 0 ] || return 0
    printf '%s\033[%d;1H\033[K' "$BG" "$COUNTDOWN_ROW"
    [ "$ARMED" = 1 ] || return 0
    printf '%s The selected entry will be booted in %s%2d%s s.\n' \
        "$PAD" "$ACCENT" "$REMAINING" "$RESET"
}

RIGHT_COL=$((WIDTH + 2))
SIDE_W=$((COLS - RIGHT_COL - 2))

side_line() {
    # row, colour, text
    printf '\033[%d;%dH%s%s%s' "$1" "$RIGHT_COL" "$2" "$3" "$RESET"
}

draw_side_panel() {
    # Only on wide screens (tablet console is 182x57).
    [ "$COLS" -ge 120 ] || return 0
    [ "$WIDTH" -ge 60 ] || return 0
    [ -f /usr/share/bootD-logo.ppm ] || return 0

    # Image logo (PPM) in the top-right corner via busybox fbsplash.
    fbw=$(cut -d, -f1 /sys/class/graphics/fb0/virtual_size 2>/dev/null)
    case "$fbw" in ''|*[!0-9]*) fbw=1280 ;; esac
    [ "$fbw" -ge 500 ] || return 0
    _left=$((fbw - 120))
    [ "$_left" -lt 0 ] && _left=0
    printf 'IMG_LEFT=%s\nIMG_TOP=0\n' "$_left" > /run/side.cfg
    fbsplash -s /usr/share/bootD-logo.ppm -i /run/side.cfg -d /dev/fb0 >/dev/null 2>&1 || true
}

draw_selected_card() {
    # Selected entry details shown under the menu list (left column).
    kind=$(menu_field /run/menu.kind "$SELECTED")
    path=$(menu_field /run/menu.path "$SELECTED")
    title=$(menu_field /run/menu.title "$SELECTED")
    size=$(menu_field /run/menu.size "$SELECTED")
    _cw=$((WIDTH - 20))
    [ "$_cw" -lt 30 ] && _cw=30

    printf '%s %sSELECTED ENTRY%s  %s%s%s\n' "$PAD" "$ACCENT" "$RESET" \
        "${ESC}[1;97m" "$(echo "$title" | cut -c1-$((WIDTH - 18)))" "$RESET"
    case "$kind" in
        os)
            dtb=$(entry_dtb "$path")
            cmdline="console=tty1"
            [ -f "$path/cmdline" ] && cmdline=$(cat "$path/cmdline")
            printf '%s %spath:%s %s   %ssize:%s %s\n' "$PAD" "$HINT" "$RESET" \
                "$(basename "$path")" "$HINT" "$RESET" "$size"
            printf '%s %skernel:%s zImage   %sinitramfs:%s initramfs.img\n' \
                "$PAD" "$HINT" "$RESET" "$HINT" "$RESET"
            printf '%s %sdtb:%s %s\n' "$PAD" "$HINT" "$RESET" "$(basename "${dtb:-none}")"
            printf '%s %scmdline:%s %s\n' "$PAD" "$HINT" "$RESET" \
                "$(echo "$cmdline" | cut -c1-$_cw)"
            ;;
        shell)
            printf '%s %sRoot shell on local console; RNDIS and SSH stay up.%s\n' "$PAD" "$FG" "$RESET"
            printf '%s %sSSH: root@172.16.42.1 over RNDIS.%s\n' "$PAD" "$HINT" "$RESET"
            printf '\n%s\n' "$PAD"
            ;;
        ssh)
            printf '%s %sStart Dropbear SSH server.%s\n' "$PAD" "$FG" "$RESET"
            printf '%s %sConnect: root@172.16.42.1 over RNDIS.%s\n' "$PAD" "$HINT" "$RESET"
            printf '\n%s\n' "$PAD"
            ;;
        explore)
            printf '%s %sBrowse and boot kernel images on the cards.%s\n' "$PAD" "$FG" "$RESET"
            printf '\n%s\n\n%s\n' "$PAD" "$PAD"
            ;;
        recovery)
            printf '%s %sReboot into TWRP recovery (S-Boot loads LBA 98304).%s\n' "$PAD" "$FG" "$RESET"
            printf '\n%s\n\n%s\n' "$PAD" "$PAD"
            ;;
        reboot)
            printf '%s %sReboot the tablet.%s\n' "$PAD" "$FG" "$RESET"
            printf '\n%s\n\n%s\n' "$PAD" "$PAD"
            ;;
        poweroff)
            printf '%s %sPower the tablet off.%s\n' "$PAD" "$FG" "$RESET"
            printf '\n%s\n\n%s\n' "$PAD" "$PAD"
            ;;
        wipe)
            printf '%s %sRemove Android Dalvik/ART and app caches.%s\n' "$PAD" "$FG" "$RESET"
            printf '%s %sUSERDATA and CACHE partitions (keeps app data).%s\n' "$PAD" "$HINT" "$RESET"
            printf '\n%s\n' "$PAD"
            ;;
        *)
            printf '\n%s\n\n%s\n\n%s\n' "$PAD" "$PAD" "$PAD"
            ;;
    esac
    printf '\n'
}

draw_screen() {
    clear
    draw_header
    rule
    printf '\n'

    titles=""
    notes=""
    sizes=""
    while IFS= read -r l; do titles="$titles$l|"; done < /run/menu.title
    while IFS= read -r l; do notes="$notes$l|"; done < /run/menu.note
    while IFS= read -r l; do sizes="$sizes$l|"; done < /run/menu.size

    i=1
    while [ "$i" -le "$MENU_N" ]; do
        title=${titles%%|*}; titles=${titles#*|}
        note=${notes%%|*}; notes=${notes#*|}
        size=${sizes%%|*}; sizes=${sizes#*|}
        [ ${#title} -gt 22 ] && title=$(echo "$title" | cut -c1-22)
        if [ "$i" -eq "$SELECTED" ]; then
            printf '%s%s  * %-22s %-10s %8s          %s\n' "$PAD" "$SEL" "$title" "$note" "$size" "$RESET"
        else
            printf '%s    %-22s %-10s %s%8s%s\n' "$PAD" "$title" "$note" "$HINT" "$size" "$RESET"
        fi
        i=$((i + 1))
    done

    draw_selected_card
    rule
    printf '%s%s %s%s\n' "$PAD" "$ACCENT" "$HINT_TEXT" "$RESET"
    COUNTDOWN_ROW=$((12 + MENU_N))
    countdown_line
    rule
    bat=$(battery_info)
    [ -n "$bat" ] && bat="   $bat"
    if [ -n "$STORE" ]; then
        dev=$(basename "$STORE_DEV" 2>/dev/null)
        printf '%s %s%s  %s%s%s\n' "$PAD" "$HINT" "$dev" "${STORE#/mnt}" "$bat" "$RESET"
    else
        printf '%s %sstore not found%s\n' "$PAD" "$HINT" "$RESET"
    fi
    boot_status_line
    draw_side_panel
}
show_message() {
    clear
    draw_header
    rule
    printf '| %-62s |\n' "  $1"
    [ -n "$2" ] && printf '| %-62s |\n' "  $2"
    rule
    printf ' Press any key to continue...\n'
    keyread 30 >/dev/null 2>&1
}

pause_key() {
    printf '\n Press any key to continue...\n'
    keyread 30 >/dev/null 2>&1
}

select_entry() {
    i=1
    while [ "$i" -le "$MENU_N" ]; do
        if [ "$i" -eq "$SELECTED" ]; then
            kind=$(menu_field /run/menu.kind "$i")
            path=$(menu_field /run/menu.path "$i")
            case "$kind" in
                os)       boot_entry "$path" ;;
                recovery) boot_recovery ;;
                shell)    debug_shell ;;
                ssh)      debug_ssh ;;
                explore)  explore_root ;;
                reboot)   do_reboot ;;
                poweroff) do_poweroff ;;
                wipe)     wipe_dalvik ;;
            esac
            return
        fi
        i=$((i + 1))
    done
}

boot_entry() {
    dir="$1"
    kernel="$dir/zImage"
    initrd="$dir/initramfs.img"
    dtb=$(entry_dtb "$dir")

    cmdline="console=tty1"
    [ -f "$dir/cmdline" ] && cmdline=$(cat "$dir/cmdline")

    clear
    draw_header
    rule
    printf '  %s\n' "$(entry_title "$dir")"
    printf '%s\n' "$FG"
    printf '  kernel:    %s\n' "$kernel"
    printf '  initramfs: %s\n' "$initrd"
    printf '  dtb:       %s\n' "$dtb"
    printf '  size:      %s\n' "$(fmt_size "$(entry_size "$dir")")"
    printf '  cmdline:   %s\n' "$(echo "$cmdline" | cut -c1-52)"
    model=$(dtb_model "$dtb")
    [ -n "$model" ] && printf '  model:     %s\n' "$model"
    printf '%s\n' "$RESET"
    rule

    if [ ! -f "$dtb" ]; then
        printf '\n  %sERROR:%s device tree not found: %s\n' "$ACCENT" "$RESET" "$dtb"
        pause_key
        return 1
    fi

    if [ -n "$STORE" ] && store_rw; then
        printf '%s\n' "$(basename "$dir")" >"$STORE/pending" 2>/dev/null || true
        sync
        store_ro
    fi

    log "kexec: $kernel $dtb $initrd"
    if ! /sbin/kexec -l "$kernel" --dtb="$dtb" --initrd="$initrd" \
            --command-line="$cmdline" >>"$LOG" 2>&1; then
        printf '\n  %sERROR:%s kexec load failed\n\n' "$ACCENT" "$RESET"
        tail -n 12 "$LOG"
        pause_key
        return 1
    fi

    printf '\n  Booting...\n'
    sync
    umount /mnt 2>/dev/null
    /sbin/kexec -e
    printf '  %sERROR:%s kexec did not start the kernel\n' "$ACCENT" "$RESET"
    pause_key
    return 1
}

read_u32() {
    dd if="$1" bs=1 skip="$2" count=4 2>/dev/null | od -An -tu4 | tr -d ' \n'
}

round_up() {
    echo $(( (($1 + $2 - 1) / $2) * $2 ))
}

extract_boot_part() {
    src="$1"
    dst="$2"
    off="$3"
    size="$4"
    page="$5"
    skip=$((off / page))
    count=$(((size + page - 1) / page))
    dd if="$src" of="$dst" bs="$page" skip="$skip" count="$count" 2>/dev/null || return 1
    # dd copies whole pages; trim the padding so the kernel/ramdisk parser
    # does not see trailing zeros.
    truncate -s "$size" "$dst" 2>/dev/null || true
    return 0
}

boot_recovery() {
    # Native handoff: ask S-Boot itself to load RECOVERY on the next boot.
    # S-Boot reads the PARAM env block in the last 1 MiB of mmcblk0p4:
    #   header[0] = 0xCAFE0003, then header[128], then int_param[].
    # int_param[PARAM_REBOOT_MODE=0] = REBOOT_MODE_RECOVERY (4) makes
    # S-Boot load the TWRP image from LBA 98304 (the 8 MiB recovery window
    # inside BOOT p5) with its own ATAGS, so no kexec/machine-id guessing
    # is involved (the old recovery kernel is pre-DT and cannot be kexec'd
    # from this DT launcher reliably).
    part=/dev/mmcblk0p4
    if [ ! -b "$part" ]; then
        show_message "PARAM partition not found" "$part"
        return 1
    fi

    sectors=$(cat /sys/class/block/mmcblk0p4/size 2>/dev/null | tr -d ' \r\n')
    case "$sectors" in
        *[!0-9]*|'') sectors=16384 ;;
    esac
    size=$((sectors * 512))
    if [ "$size" -le 1048576 ]; then
        show_message "PARAM partition is too small" "size=$size"
        return 1
    fi
    env_off=$((size - 1048576))
    mode_off=$((env_off + 512))

    hdr=$(dd if="$part" bs=4 count=1 skip=$((env_off / 4)) 2>/dev/null | od -An -tx1 | tr -d ' \n')
    if [ "$hdr" != "0300feca" ]; then
        show_message "PARAM env header mismatch, refusing to write" "header=$hdr"
        return 1
    fi

    clear
    draw_header
    rule
    printf '  partition: %s (PARAM)\n' "$part"
    printf '  reboot mode: recovery (4)\n'
    printf '  S-Boot will load TWRP from LBA 98304\n'
    rule

    log "recovery: PARAM reboot-mode=4 at offset $mode_off"
    if ! printf '\004\000\000\000' | dd of="$part" bs=4 seek=$((mode_off / 4)) \
            conv=notrunc,fsync >>"$LOG" 2>&1; then
        printf '\n  %sERROR:%s cannot write PARAM reboot mode\n' "$ACCENT" "$RESET"
        pause_key
        return 1
    fi
    sync

    mode=$(dd if="$part" bs=4 count=1 skip=$((mode_off / 4)) 2>/dev/null | od -An -tx1 | tr -d ' \n')
    if [ "$mode" != "04000000" ]; then
        printf '\n  %sERROR:%s PARAM readback mismatch: %s\n' "$ACCENT" "$RESET" "$mode"
        pause_key
        return 1
    fi

    printf '\n  Rebooting into recovery...\n'
    sync
    umount /mnt 2>/dev/null
    reboot -f 2>/dev/null || reboot
    printf '\n  %sERROR:%s reboot did not happen\n' "$ACCENT" "$RESET"
    pause_key
    return 1
}

boot_image() {
    img="$1"
    if [ ! -f "$img" ]; then
        show_message "Image not found" "$img"
        return 1
    fi

    dd if="$img" of=/run/img.hdr bs=2048 count=1 2>/dev/null
    magic=$(dd if=/run/img.hdr bs=1 count=8 2>/dev/null)
    if [ "$magic" != "ANDROID!" ]; then
        show_message "Not an Android boot image" "$img"
        return 1
    fi

    page=$(read_u32 /run/img.hdr 36)
    ksz=$(read_u32 /run/img.hdr 8)
    rsz=$(read_u32 /run/img.hdr 16)
    ssz=$(read_u32 /run/img.hdr 24)
    hdrver=$(read_u32 /run/img.hdr 40)
    [ -n "$page" ] || page=2048
    [ -n "$ksz" ] || ksz=0
    [ -n "$rsz" ] || rsz=0
    [ -n "$ssz" ] || ssz=0
    [ -n "$hdrver" ] || hdrver=0
    [ "$page" -ge 2048 ] || page=2048
    if [ "$ksz" -le 0 ] || [ "$rsz" -le 0 ]; then
        show_message "Boot image header is invalid" "kernel=$ksz ramdisk=$rsz"
        return 1
    fi

    koff=$page
    roff=$((koff + $(round_up "$ksz" "$page")))
    soff=$((roff + $(round_up "$rsz" "$page")))
    after=$((soff + $(round_up "$ssz" "$page")))
    rdtbo_size=0
    dtb_size=0
    dtb_off=0

    if [ "$hdrver" -ge 1 ]; then
        rdtbo_size=$(read_u32 /run/img.hdr 1632)
        [ -n "$rdtbo_size" ] || rdtbo_size=0
        after=$((after + $(round_up "$rdtbo_size" "$page")))
    fi
    if [ "$hdrver" -ge 2 ]; then
        dtb_size=$(read_u32 /run/img.hdr 1648)
        [ -n "$dtb_size" ] || dtb_size=0
        dtb_off=$after
    fi

    cmdline=$(dd if=/run/img.hdr bs=1 skip=64 count=512 2>/dev/null | tr -d '\000' | tr -s ' ' | sed 's/^ *//; s/ *$//')
    [ -n "$cmdline" ] || cmdline="console=tty1"
    case "$cmdline" in
        *console=*) ;;
        *) cmdline="console=tty1 $cmdline" ;;
    esac
    case "$cmdline" in
        *androidboot.hardware=*) ;;
        *) cmdline="$cmdline androidboot.hardware=smdk4x12" ;;
    esac

    if ! extract_boot_part "$img" /run/img.kernel "$koff" "$ksz" "$page"; then
        printf '\n  %sERROR:%s cannot read kernel\n' "$ACCENT" "$RESET"
        pause_key
        return 1
    fi
    if ! extract_boot_part "$img" /run/img.ramdisk "$roff" "$rsz" "$page"; then
        printf '\n  %sERROR:%s cannot read ramdisk\n' "$ACCENT" "$RESET"
        pause_key
        return 1
    fi

    dtb_where="none (ATAGS)"
    if [ "$dtb_size" -gt 0 ]; then
        if ! extract_boot_part "$img" /run/img.dtb "$dtb_off" "$dtb_size" "$page"; then
            printf '\n  %sERROR:%s cannot read dtb\n' "$ACCENT" "$RESET"
            pause_key
            return 1
        fi
        dtb_where="$dtb_size bytes (header)"
    else
        # DTB appended to the zImage (cat zImage dtb): the zImage header
        # stores the compressed-image end offset at 0x2c, which is exactly
        # where an appended DTB starts. Validate FDT magic + totalsize
        # there instead of scanning the blob (busybox grep has no -b).
        zend=$(read_u32 /run/img.kernel 44)
        case "$zend" in
            *[!0-9]*|'') zend=0 ;;
        esac
        if [ "$zend" -gt 0 ] && [ "$zend" -lt "$ksz" ]; then
            magic4=$(dd if=/run/img.kernel bs=1 skip="$zend" count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
            if [ "$magic4" = "d00dfeed" ]; then
                fdt_hex=$(dd if=/run/img.kernel bs=1 skip=$((zend + 4)) count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
                fdt_tot=$(printf '%d' "0x$fdt_hex" 2>/dev/null || echo 0)
                case "$fdt_tot" in
                    *[!0-9]*|'') fdt_tot=0 ;;
                esac
                if [ "$fdt_tot" -gt 0 ] && [ $((zend + fdt_tot)) -le "$ksz" ]; then
                    dd if=/run/img.kernel of=/run/img.dtb bs=1 skip="$zend" count="$fdt_tot" 2>/dev/null
                    dtb_size=$(stat -c %s /run/img.dtb 2>/dev/null || echo 0)
                    [ "$dtb_size" -gt 0 ] && dtb_where="$dtb_size bytes (appended)"
                fi
            fi
        fi
    fi

    clear
    draw_header
    rule
    printf '  image:     %s\n' "$img"
    printf '  size:      %s\n' "$(fmt_size "$(stat -c %s "$img" 2>/dev/null || echo 0)")"
    printf '  header:    v%s, page %s\n' "$hdrver" "$page"
    printf '  kernel:    %s bytes\n' "$ksz"
    printf '  ramdisk:   %s bytes\n' "$rsz"
    printf '  dtb:       %s\n' "$dtb_where"
    printf '  cmdline:   %s\n' "$(echo "$cmdline" | cut -c1-52)"
    if [ "$dtb_size" -gt 0 ]; then
        model=$(dtb_model /run/img.dtb)
        [ -n "$model" ] && printf '  model:     %s\n' "$model"
    fi
    rule

    if [ "$dtb_size" -gt 0 ]; then
        log "kexec image: $img dtb=$dtb_size cmdline=$cmdline"
        if ! /sbin/kexec -l /run/img.kernel --dtb=/run/img.dtb \
                --initrd=/run/img.ramdisk --command-line="$cmdline" >>"$LOG" 2>&1; then
            printf '\n  %sERROR:%s kexec load failed\n\n' "$ACCENT" "$RESET"
            tail -n 12 "$LOG"
            pause_key
            return 1
        fi
    else
        # Legacy pre-DT kernel: load via ATAGS. The launcher kernel passes
        # MACH_TYPE_SMDK4412 (3765) for ATAGS loads and exports the S-Boot
        # tag list in /proc/atags; kexec also synthesizes tags if absent.
        log "kexec image: $img atags cmdline=$cmdline"
        if ! /sbin/kexec -l /run/img.kernel --atags \
                --initrd=/run/img.ramdisk --command-line="$cmdline" >>"$LOG" 2>&1; then
            printf '\n  %sERROR:%s kexec load failed\n\n' "$ACCENT" "$RESET"
            tail -n 12 "$LOG"
            pause_key
            return 1
        fi
    fi

    printf '\n  Booting image...\n'
    sync
    /sbin/kexec -e
    printf '  %sERROR:%s kexec did not start the image\n' "$ACCENT" "$RESET"
    pause_key
    return 1
}

do_reboot() {
    clear
    draw_header
    rule
    printf '  Rebooting...\n'
    sync
    umount /mnt 2>/dev/null
    reboot -f 2>/dev/null || reboot
    printf '\n  %sERROR:%s reboot did not happen\n' "$ACCENT" "$RESET"
    pause_key
}

do_poweroff() {
    clear
    draw_header
    rule
    printf '  Powering off...\n'
    sync
    umount /mnt 2>/dev/null
    poweroff -f 2>/dev/null || poweroff
    printf '\n  %sERROR:%s power off did not happen\n' "$ACCENT" "$RESET"
    pause_key
}

load_mod() {
    name="$1"
    src="$2"
    [ -f "$src" ] || return 1
    gunzip -c "$src" > "/run/modules/$name.ko" 2>/dev/null || return 1
    insmod "/run/modules/$name.ko" 2>>/run/rndis.log
}

setup_rndis() {
    : > /run/rndis.log
    mkdir -p /run/modules

    moddir="/lib/modules/$(uname -r)"
    load_mod configfs "$moddir/kernel/fs/configfs/configfs.ko.gz"
    load_mod libcomposite "$moddir/kernel/drivers/usb/gadget/libcomposite.ko.gz"
    load_mod u_ether "$moddir/kernel/drivers/usb/gadget/function/u_ether.ko.gz"
    load_mod usb_f_rndis "$moddir/kernel/drivers/usb/gadget/function/usb_f_rndis.ko.gz"

    mkdir -p /sys/kernel/config
    mount -t configfs configfs /sys/kernel/config 2>/dev/null
    if [ ! -d /sys/kernel/config/usb_gadget ]; then
        echo "configfs usb_gadget is unavailable" >> /run/rndis.log
        return 1
    fi

    G=/sys/kernel/config/usb_gadget/g1
    mkdir -p "$G" 2>/dev/null
    echo 0x04e8 > "$G/idVendor" 2>/dev/null
    echo 0x6860 > "$G/idProduct" 2>/dev/null
    mkdir -p "$G/strings/0x409" 2>/dev/null
    echo "Samsung" > "$G/strings/0x409/manufacturer" 2>/dev/null
    echo "bootD" > "$G/strings/0x409/serialnumber" 2>/dev/null
    echo "bootD debug RNDIS" > "$G/strings/0x409/product" 2>/dev/null
    mkdir -p "$G/functions/rndis.usb0" 2>/dev/null
    mkdir -p "$G/configs/c.1/strings/0x409" 2>/dev/null
    echo "RNDIS" > "$G/configs/c.1/strings/0x409/configuration" 2>/dev/null
    [ -e "$G/configs/c.1/rndis.usb0" ] || ln -s "$G/functions/rndis.usb0" "$G/configs/c.1/rndis.usb0" 2>/dev/null

    udc=$(ls /sys/class/udc 2>/dev/null | head -n1)
    if [ -z "$udc" ]; then
        echo "no UDC found (USB port in host mode?)" >> /run/rndis.log
        return 1
    fi
    if [ -z "$(cat "$G/UDC" 2>/dev/null)" ]; then
        echo "$udc" > "$G/UDC" 2>/dev/null || {
            echo "cannot bind UDC $udc" >> /run/rndis.log
            return 1
        }
    fi

    iface=""
    i=0
    while [ "$i" -lt 50 ]; do
        iface=$(cat "$G/functions/rndis.usb0/ifname" 2>/dev/null)
        if [ -n "$iface" ] && [ -e "/sys/class/net/$iface" ]; then
            break
        fi
        usleep 100000
        i=$((i + 1))
    done
    [ -n "$iface" ] || iface=usb0

    ifconfig "$iface" 172.16.42.1 netmask 255.255.255.0 up 2>>/run/rndis.log || return 1
    echo 1 > /proc/sys/net/ipv4/ip_forward 2>/dev/null

    if ! pidof unudhcpd >/dev/null 2>&1; then
        unudhcpd -i "$iface" -s 172.16.42.1 -c 172.16.42.2 >>/run/rndis.log 2>&1 &
    fi
    RNDIS_IFACE="$iface"
    echo "RNDIS ready on $iface" >> /run/rndis.log
    return 0
}

start_ssh() {
    [ -x /usr/sbin/dropbear ] || return 1
    [ -f /etc/dropbear/dropbear_ed25519_host_key ] || return 1
    if pidof dropbear >/dev/null 2>&1; then
        return 0
    fi
    : > /run/dropbear.log
    /usr/sbin/dropbear -F -E -p 22 -P /run/dropbear.pid \
        -r /etc/dropbear/dropbear_ed25519_host_key >>/run/dropbear.log 2>&1 &
    sleep 1
    pidof dropbear >/dev/null 2>&1
}

draw_debug() {
    clear
    draw_header
    rule
    printf '| %-62s |\n' "  RNDIS interface: ${RNDIS_IFACE:-?}"
    printf '| %-62s |\n' "  Device address:  172.16.42.1/24"
    printf '| %-62s |\n' "  SSH:             root@172.16.42.1"
    printf '| %-62s |\n' "  Password:        set in rootfs/etc/shadow"
    printf '| %-62s |\n' "  Host:            DHCP 172.16.42.2 or static"
    rule
    printf ' %sLogs:%s /run/rndis.log  /run/dropbear.log\n' "$HINT" "$RESET"
    rule
}

debug_start() {
    clear
    draw_header
    rule
    printf '  Loading USB gadget modules...\n'
    if ! setup_rndis; then
        show_message "RNDIS failed" "See /run/rndis.log"
        return 1
    fi
    printf '  Starting dropbear...\n'
    if ! start_ssh; then
        show_message "SSH failed" "See /run/dropbear.log"
        return 1
    fi
    return 0
}

debug_shell() {
    debug_start || return 1
    draw_debug
    printf '\n Dropping to local shell. SSH is also available.\n'
    show_cursor
    cd /
    exec /bin/sh
}

debug_ssh() {
    debug_start || return 1
    draw_debug
    printf '\n Press any key to return to the menu. SSH stays up.\n'
    keyread 300 >/dev/null 2>&1
    return 0
}

ensure_userdata() {
    if mountpoint -q /ud; then
        if [ -d /ud/media/0 ]; then UDATA_ROOT=/ud/media/0; else UDATA_ROOT=/ud; fi
        return 0
    fi
    [ -b /dev/mmcblk0p12 ] || return 1
    mount -o ro /dev/mmcblk0p12 /ud 2>/dev/null || return 1
    if [ -d /ud/media/0 ]; then UDATA_ROOT=/ud/media/0; else UDATA_ROOT=/ud; fi
}

index_file() {
    [ -n "$STORE" ] || return 1
    echo "$STORE/.imgindex/$(echo "$1" | md5sum | cut -d' ' -f1)"
}

draw_scan() {
    clear
    draw_header
    rule
    printf '| %-62s |\n' "  Scanning: $(basename "$1")"
    printf '| %-62s |\n' "  magic ANDROID!, limit 5 s"
    printf '| %-62s |\n' "  $1"
    rule
}

scan_dir() {
    dir="$1"
    EX_N=0
    EX_TIMEOUT=0
    : > /run/ex.list

    mt=$(stat -c %Y "$dir" 2>/dev/null || echo 0)
    idx=""
    if [ -n "$STORE" ]; then
        idx=$(index_file "$dir")
        if [ -f "$idx" ] && [ "$(head -n1 "$idx" 2>/dev/null)" = "# $mt" ]; then
            if ! { [ "$dir" = "$UDATA_ROOT" ] && [ "$(cat "$STORE/index_needed" 2>/dev/null)" = 1 ]; }; then
                tail -n +2 "$idx" > /run/ex.list
                EX_N=$(wc -l < /run/ex.list | tr -d ' ')
                return 0
            fi
        fi
    fi

    draw_scan "$dir"
    : > /run/ex.raw
    rm -f /run/ex.timeout
    start=$(date +%s)

    timeout 5 find "$dir" -maxdepth 1 -type d -print 2>/dev/null | while IFS= read -r p; do
        [ "$p" = "$dir" ] && continue
        name=$(basename "$p")
        case "$name" in
            .*|lost+found) continue ;;
        esac
        echo "D|$p" >> /run/ex.raw
    done

    now=$(date +%s)
    [ $((now - start)) -ge 5 ] && touch /run/ex.timeout
    if [ ! -e /run/ex.timeout ]; then
        rem=$((5 - (now - start)))
        [ "$rem" -lt 1 ] && rem=1
        timeout "$rem" find "$dir" -maxdepth 1 -type f -iname '*.img' -print 2>/dev/null | while IFS= read -r p; do
            now=$(date +%s)
            if [ $((now - start)) -ge 5 ]; then
                touch /run/ex.timeout
                break
            fi
            magic=$(dd if="$p" bs=1 count=8 2>/dev/null)
            [ "$magic" = "ANDROID!" ] || continue
            sz=$(stat -c %s "$p" 2>/dev/null || echo 0)
            echo "I|$p|$sz" >> /run/ex.raw
        done
    fi
    [ -e /run/ex.timeout ] && EX_TIMEOUT=1

    grep '^D|' /run/ex.raw 2>/dev/null | sort > /run/ex.dirs
    grep '^I|' /run/ex.raw 2>/dev/null | sort > /run/ex.imgs
    cat /run/ex.dirs /run/ex.imgs > /run/ex.list
    EX_N=$(wc -l < /run/ex.list | tr -d ' ')

    if [ -n "$STORE" ] && [ "$EX_TIMEOUT" = 0 ] && [ -n "$idx" ]; then
        { echo "# $mt"; cat /run/ex.list; } > /run/ex.cache
        if store_rw; then
            mkdir -p "$STORE/.imgindex" 2>/dev/null
            cp /run/ex.cache "$idx" 2>/dev/null
            [ "$dir" = "$UDATA_ROOT" ] && echo 0 > "$STORE/index_needed"
            store_ro
        fi
    fi
}

draw_explore() {
    dir="$1"
    sel="$2"
    clear
    draw_header
    rule
    printf '| %-62s |\n' "  $dir"
    rule

    if [ "$sel" -eq 1 ]; then
        printf '%s%s  * %-54s%s\n' "$PAD" "$SEL" "<- back" "$RESET"
    else
        printf '%s    %-54s\n' "$PAD" "<- back"
    fi

    i=1
    while IFS= read -r line; do
        kind=${line%%|*}
        rest=${line#*|}
        path=${rest%%|*}
        sz=${rest#*|}
        name=$(basename "$path")
        label="$name"
        if [ "$kind" = D ]; then
            size=""
        else
            size=$(fmt_size "$sz")
        fi
        [ ${#label} -gt 22 ] && label=$(echo "$label" | cut -c1-22)
        if [ "$sel" -eq $((i + 1)) ]; then
            printf '%s%s  * %-22s %8s %s\n' "$PAD" "$SEL" "$label" "$size" "$RESET"
        else
            printf '%s    %-22s %8s\n' "$PAD" "$label" "$size"
        fi
        i=$((i + 1))
    done < /run/ex.list

    if [ "$EX_N" -eq 0 ]; then
        printf '%s%s    not found%s\n' "$PAD" "$WARN" "$RESET"
    fi
    rule
    printf ' %sVol+%s / %sVol-%s  select     %sPower%s  open / boot\n' \
        "$ACCENT" "$RESET" "$ACCENT" "$RESET" "$ACCENT" "$RESET"
    rule
}

explore_dir() {
    dir="$1"
    sel=1
    while :; do
        scan_dir "$dir"
        [ "$sel" -gt $((EX_N + 1)) ] && sel=$((EX_N + 1))
        draw_explore "$dir" "$sel"
        key=$(keyread 30)
        [ -z "$key" ] && continue
        n=$((EX_N + 1))
        case "$key" in
            115|103)
                sel=$((sel - 1))
                [ "$sel" -lt 1 ] && sel=$n
                ;;
            114|108)
                sel=$((sel + 1))
                [ "$sel" -gt "$n" ] && sel=1
                ;;
            116|28|57)
                if [ "$sel" -eq 1 ]; then
                    return 0
                fi
                idx=$((sel - 1))
                line=$(sed -n "${idx}p" /run/ex.list)
                kind=${line%%|*}
                rest=${line#*|}
                path=${rest%%|*}
                if [ "$kind" = D ]; then
                    explore_dir "$path"
                    sel=1
                else
                    boot_image "$path"
                    sel=1
                fi
                ;;
        esac
    done
}

explore_root() {
    if ! ensure_userdata; then
        show_message "USERDATA is not mounted" "Tried /dev/mmcblk0p12"
        return 1
    fi
    explore_dir "$UDATA_ROOT"
}

wipe_dalvik() {
    clear
    draw_header
    rule
    printf '\n  %sWipe Dalvik/ART cache%s\n\n' "${ESC}[1;97m" "$RESET"
    printf '  Removes dalvik-cache and application cache directories:\n'
    printf '    USERDATA: /data/dalvik-cache, /data/data/*/cache\n'
    printf '    CACHE:    /cache/dalvik-cache\n'
    printf '  Application data itself is kept.\n\n'
    printf '  %sPower%s = wipe    %sVol+%s = cancel\n' \
        "$ACCENT" "$RESET" "$ACCENT" "$RESET"
    rule
    while :; do
        k=$(keyread 30)
        case "$k" in
            116|28|57) break ;;
            115|103|'') return 0 ;;
        esac
    done

    clear
    draw_header
    rule
    printf '\n  Wiping Dalvik/ART cache...\n\n'

    ok=0
    failed=0

    if [ -b /dev/mmcblk0p12 ]; then
        if mountpoint -q /ud; then
            mount -o remount,rw /ud 2>/dev/null || true
        else
            mkdir -p /ud
            mount -o rw /dev/mmcblk0p12 /ud 2>/dev/null || failed=1
        fi
        if mountpoint -q /ud; then
            rm -rf /ud/dalvik-cache /ud/data/dalvik-cache 2>/dev/null
            for d in /ud/data/*/cache /ud/data/user/0/*/cache /ud/data/user_de/0/*/cache; do
                [ -d "$d" ] && rm -rf "$d" 2>/dev/null
            done
            sync
            ok=1
            umount /ud 2>/dev/null || mount -o remount,ro /ud 2>/dev/null || true
        fi
    else
        failed=1
    fi

    if [ -b /dev/mmcblk0p8 ]; then
        mkdir -p /cache
        if mount -o rw /dev/mmcblk0p8 /cache 2>/dev/null; then
            rm -rf /cache/dalvik-cache 2>/dev/null
            sync
            ok=1
            umount /cache 2>/dev/null || true
        fi
    fi

    if [ "$ok" = 1 ]; then
        if [ "$failed" = 1 ]; then
            show_message "Dalvik/ART cache wiped" "USERDATA was not mounted; CACHE done"
        else
            show_message "Dalvik/ART cache wiped" "USERDATA and CACHE cleaned"
        fi
    else
        show_message "Wipe failed" "Could not mount USERDATA/CACHE"
    fi
    return 0
}

# ---- main ----
hide_cursor
find_store || true
if [ -n "$STORE" ]; then
    INDEX_NEEDED=$(cat "$STORE/index_needed" 2>/dev/null | tr -d ' \r\n')
    [ -n "$INDEX_NEEDED" ] || INDEX_NEEDED=1
else
    INDEX_NEEDED=0
fi

# Debug hook: if /boot/p4note/debug-ssh exists, bring up RNDIS+dropbear
# before the menu (remove the flag to disable; created on demand from pmOS).
if [ -n "$STORE" ] && [ -f "$STORE/debug-ssh" ]; then
    log "debug-ssh flag present, starting RNDIS+SSH"
    setup_rndis && start_ssh
fi

collect_entries
read_default_entry
update_entry_index
build_menu
draw_screen

while :; do
    key=$(keyread 1)
    if [ -n "$key" ]; then
        ARMED=0
        case "$key" in
            115|103) # Vol+ / Up
                SELECTED=$((SELECTED - 1))
                [ "$SELECTED" -lt 1 ] && SELECTED=$MENU_N
                draw_screen
                ;;
            114|108) # Vol- / Down
                SELECTED=$((SELECTED + 1))
                [ "$SELECTED" -gt "$MENU_N" ] && SELECTED=1
                draw_screen
                ;;
            116|28|57) # Power / Enter / Space
                select_entry
                REMAINING=$DEFAULT_TIMEOUT
                draw_screen
                ;;
            *)
                countdown_line
                ;;
        esac
    elif [ "$ARMED" = 1 ]; then
        REMAINING=$((REMAINING - 1))
        if [ "$REMAINING" -le 0 ]; then
            select_entry
            REMAINING=$DEFAULT_TIMEOUT
            ARMED=0
            draw_screen
        else
            countdown_line
        fi
    fi
done
