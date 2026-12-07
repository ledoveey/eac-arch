# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Setup step: mount the EFI system partition at /boot.
#
# eac-setup and the EAC kernel package expect the ESP at /boot: the kernel
# and initramfs are installed to /boot and systemd-boot loads them from the
# ESP. An ESP at /efi or /boot/efi is moved:
#   1. /boot (root file system only) is saved in the backup directory,
#   2. the ESP is unmounted and its fstab entry changed to /boot,
#   3. the ESP is mounted at /boot, over the old directory, whose files stay
#      untouched underneath (the old boot path keeps finding them),
#   4. the current kernels, initramfs and microcode images are copied onto
#      the ESP, and mkinitcpio presets that point into the old mount point
#      are changed to /boot.
# A separate /boot partition or an ESP missing from fstab is refused by
# check / setup before anything changes.

ESP_MOVED=0

fstab_esp_lines() {
    # fstab_esp_lines <fstab text> <mount point>: number of active entries.
    awk -v m="$2" '$1 !~ /^#/ && NF >= 2 && $2 == m { n++ } END { print n + 0 }' <<< "$1"
}

fstab_move() {
    # fstab_move <fstab text> <old mount point> <new mount point>: prints the
    # fstab with the mount point of that one entry changed. Other lines are
    # kept byte for byte.
    awk -v o="$2" -v n="$3" '
        $1 !~ /^#/ && NF >= 2 && $2 == o {
            i = index($0, $1) + length($1)
            rest = substr($0, i)
            match(rest, /^[[:space:]]+/)
            sep = substr(rest, 1, RLENGTH)
            rest = substr(rest, RLENGTH + 1 + length(o))
            print substr($0, 1, i - 1) sep n rest
            next
        }
        { print }
    ' <<< "$1"
}

boot_files() {
    # Kernel, initramfs and microcode images directly in /boot (names only).
    local f
    for f in "$(sysfile /boot)"/vmlinuz-* "$(sysfile /boot)"/initramfs-*.img "$(sysfile /boot)"/*-ucode.img; do
        if [ -f "$f" ]; then
            basename -- "$f"
        fi
    done
}

setup_esp_preflight() {
    # Refuses layouts this step cannot move, before any change is made.
    local fstab n
    if [ "$BOOT_ESP" = /boot ]; then
        return 0
    fi
    case "$BOOT_ESP" in
        /efi|/boot/efi) ;;
        *) die "ESP at $BOOT_ESP: only /efi and /boot/efi can be moved to /boot" 20 ;;
    esac
    if ! fstab=$(sys_cat /etc/fstab); then
        die "cannot read /etc/fstab" 20
    fi
    n=$(fstab_esp_lines "$fstab" "$BOOT_ESP")
    if [ "$n" -ne 1 ]; then
        die "expected exactly one /etc/fstab entry for $BOOT_ESP, found $n (mounted by systemd-gpt-auto-generator?). Move the ESP to /boot by hand, then run setup again." 20
    fi
    if [ "$(fstab_esp_lines "$fstab" /boot)" -ne 0 ]; then
        die "/etc/fstab already has an entry for /boot" 20
    fi
}

setup_esp() {
    local old=$BOOT_ESP fstab f p content saved files
    if [ "$old" = /boot ]; then
        ok "ESP is mounted at /boot"
        return 0
    fi
    info "Moving the ESP from $old to /boot"
    fstab=$(sys_cat /etc/fstab)
    saved="$ACT_BACKUP_DIR/boot"
    # Listed now: once the ESP is mounted at /boot, these are hidden.
    files=$(boot_files)

    # The backup of /boot (root file system only, see act_backup) is the
    # source for the copies below, because the ESP mount hides /boot.
    act_backup /boot
    act_run "mount $old" umount "$old"
    fstab_move "$fstab" "$old" /boot | act_write /etc/fstab 644
    act_run - systemctl daemon-reload
    act_run "umount /boot" mount /boot
    ESP_MOVED=1

    while IFS= read -r f; do
        if [ -n "$f" ]; then
            act_copy "$saved/$f" "/boot/$f" 644
        fi
    done <<< "$files"

    for p in "$(sysfile /etc/mkinitcpio.d)"/*.preset; do
        if [ ! -f "$p" ]; then
            continue
        fi
        content=$(cat -- "$p")
        case "$content" in
            *"$old/"*)
                printf '%s\n' "${content//"$old/"//boot/}" | act_write "/etc/mkinitcpio.d/$(basename -- "$p")" 644 ;;
        esac
    done
    BOOT_ESP=/boot
}
