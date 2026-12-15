# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: boot loader, ESP mount point and free space, initramfs setup.
#
# eac-setup (systemd-boot mode) requires the ESP at /boot: the EAC kernel is
# installed to /boot and loaded from the ESP. A layout with the ESP at /efi
# or /boot/efi is migrated by setup; a separate /boot partition is not.

BOOT_ESP=""
BOOT_LOADER=""       # systemd-boot | grub | limine | refind | uki | shim | zfsbootmenu | unknown
BOOT_ESP_READABLE=0
MOUNTS=""
ROOT_ENCRYPTED=0
SD_SIGNED=/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed

mount_load() {
    if [ -n "$MOUNTS" ]; then
        return 0
    fi
    if ! MOUNTS=$(cmd_output findmnt -rn -o TARGET,FSTYPE,SOURCE 2>/dev/null); then
        MOUNTS=""
    fi
}

mount_field() {
    # mount_field <target> <2=fstype|3=source>
    awk -v t="$1" -v f="$2" '$1 == t { print $f; exit }' <<< "$MOUNTS"
}

df_field() {
    # df_field <target> <2=avail|3=size>: bytes.
    local out
    if ! out=$(cmd_output df -l -B1 --output=target,avail,size 2>/dev/null); then
        return 1
    fi
    awk -v t="$1" -v f="$2" '$1 == t { print $f; exit }' <<< "$out"
}

file_size() {
    # file_size </absolute/path>: size in bytes, or nothing.
    local f
    f=$(sysfile "$1")
    if [ -f "$f" ]; then
        stat -c %s -- "$f"
    fi
}

conf_array() {
    # conf_array <file> <NAME>: words of the last NAME=( ... ) in a bash-style
    # config, without executing it. Handles arrays over several lines, quotes
    # and comments. Prints nothing (rc 1) when NAME is not assigned.
    awk -v name="$2" '
        { sub(/(^|[[:space:]])#.*/, "") }
        !open && $0 ~ "^[[:space:]]*" name "=\\(" {
            sub("^[[:space:]]*" name "=\\(", ""); open = 1; buf = ""; found = 1
        }
        open {
            i = index($0, ")")
            if (i) { buf = buf " " substr($0, 1, i - 1); open = 0; last = buf }
            else { buf = buf " " $0 }
        }
        END { if (!found) exit 1; gsub(/["\047]/, "", last); gsub(/[[:space:]]+/, " ", last)
              sub(/^ /, "", last); sub(/ $/, "", last); print last }
    ' "$1"
}

conf_scalar() {
    # conf_scalar <file> <name>: value of the last name=value line, quotes
    # removed, without executing the file. Rc 1 when not assigned.
    local v
    v=$(sed -n "s/^[[:space:]]*$2=//p" "$1" | tail -n1)
    if [ -z "$v" ]; then
        if ! grep -q "^[[:space:]]*$2=" "$1"; then
            return 1
        fi
    fi
    v=${v%%[[:space:]]#*}
    v=${v%"${v##*[![:space:]]}"}
    v=${v#[\"\']}
    v=${v%[\"\']}
    printf '%s' "$v"
}

mkinitcpio_vars() {
    # Prints "HOOKS ...", "FILES ...", "MODULES ..." from /etc/mkinitcpio.conf
    # and its drop-ins (later files win, like mkinitcpio). The files are
    # parsed as text, never sourced: check must not execute anything.
    local conf f var val
    local -A got=([HOOKS]="" [FILES]="" [MODULES]="")
    conf=$(sysfile /etc/mkinitcpio.conf)
    if [ ! -r "$conf" ]; then
        return 1
    fi
    for f in "$conf" "$(sysfile /etc/mkinitcpio.conf.d)"/*.conf; do
        if [ ! -f "$f" ]; then
            continue
        fi
        for var in HOOKS FILES MODULES; do
            if val=$(conf_array "$f" "$var"); then
                got[$var]=$val
            fi
        done
    done
    printf 'HOOKS %s\n' "${got[HOOKS]}"
    printf 'FILES %s\n' "${got[FILES]}"
    printf 'MODULES %s\n' "${got[MODULES]}"
}

_identify_loader_file() {
    # _identify_loader_file </absolute/path on the ESP>
    local f
    f=$(sysfile "$1")
    if [ ! -f "$f" ]; then
        return 1
    fi
    if LC_ALL=C grep -aqF 'systemd-boot' "$f"; then printf 'systemd-boot'; return 0; fi
    if LC_ALL=C grep -aqiF 'shim' "$f"; then
        if LC_ALL=C grep -aqF 'MokManager' "$f"; then printf 'shim'; return 0; fi
    fi
    if LC_ALL=C grep -aqF 'GNU GRUB' "$f"; then printf 'grub'; return 0; fi
    if LC_ALL=C grep -aqF 'Limine' "$f"; then printf 'limine'; return 0; fi
    if LC_ALL=C grep -aqF 'rEFInd' "$f"; then printf 'refind'; return 0; fi
    return 1
}

detect_boot_loader() {
    local info="" cur line path
    info=$(efivar_string LoaderInfo "$EFI_LOADER_GUID" 2>/dev/null || true)
    case "${info,,}" in
        systemd-boot*) BOOT_LOADER=systemd-boot; return 0 ;;
        *limine*) BOOT_LOADER=limine; return 0 ;;
        *refind*) BOOT_LOADER=refind; return 0 ;;
    esac
    if efivar_exists StubInfo "$EFI_LOADER_GUID"; then
        BOOT_LOADER=uki
        # ZFSBootMenu EFI images are built on systemd-stub, and StubInfo is
        # still set after ZFSBootMenu kexecs into the real kernel.
        if efi_load_bootmgr; then
            line=$(efi_boot_entry "$(efi_boot_current)")
            case "${line,,}" in
                *zfsbootmenu*|*"\\efi\\zbm\\"*) BOOT_LOADER=zfsbootmenu ;;
            esac
        fi
        return 0
    fi
    BOOT_LOADER=unknown
    if ! efi_load_bootmgr; then
        return 0
    fi
    cur=$(efi_boot_current)
    line=$(efi_boot_entry "$cur")
    path=${line,,}
    case "$path" in
        *shim*) BOOT_LOADER=shim ;;
        *zfsbootmenu*|*"\\efi\\zbm\\"*) BOOT_LOADER=zfsbootmenu ;;
        *grub*) BOOT_LOADER=grub ;;
        *limine*) BOOT_LOADER=limine ;;
        *refind*) BOOT_LOADER=refind ;;
        *"\\efi\\linux\\"*) BOOT_LOADER=uki ;;
        *"\\efi\\systemd\\"*) BOOT_LOADER=systemd-boot ;;
        *"\\efi\\boot\\bootx64.efi"*)
            if [ -n "$BOOT_ESP" ]; then
                if sys_readable "$BOOT_ESP/EFI/BOOT/BOOTX64.EFI"; then
                    BOOT_LOADER=$(_identify_loader_file "$BOOT_ESP/EFI/BOOT/BOOTX64.EFI" || printf 'unknown')
                fi
            fi ;;
    esac
}

detect_boot() {
    local area=boot bootpath="" bootfs avail size need img s f vars hooks preset p
    local name uki image n fb grubcfg shown

    mount_load
    if have_cmd bootctl; then
        BOOT_ESP=$(cmd_output bootctl --print-esp-path 2>/dev/null || true)
        bootpath=$(cmd_output bootctl --print-boot-path 2>/dev/null || true)
    fi
    if [ -z "$BOOT_ESP" ]; then
        for p in /efi /boot /boot/efi; do
            if [ "$(mount_field "$p" 2)" = vfat ]; then
                BOOT_ESP=$p
                break
            fi
        done
    fi
    if sys_readable "${BOOT_ESP:-/nonexistent}"; then
        BOOT_ESP_READABLE=1
    fi

    # --- ESP layout ---
    if [ -z "$BOOT_ESP" ]; then
        add_finding blocker "$area" esp.missing "No mounted EFI system partition found"
    elif [ -n "$bootpath" ] && [ "$bootpath" != "$BOOT_ESP" ]; then
        add_finding blocker "$area" esp.xbootldr "Separate XBOOTLDR partition at $bootpath (ESP at $BOOT_ESP)" \
            "Not supported yet: eac-setup needs kernels and loader on the ESP mounted at /boot."
    elif [ "$BOOT_ESP" = /boot ]; then
        add_finding ok "$area" esp.boot "ESP mounted at /boot"
    else
        case "$BOOT_ESP" in
            /efi|/boot/efi)
                bootfs=$(mount_field /boot 2)
                if [ -n "$bootfs" ]; then
                    add_finding blocker "$area" esp.separate-boot "Separate /boot partition ($bootfs) with the ESP at $BOOT_ESP" \
                        "Not supported yet: the kernels would have to move onto the ESP."
                else
                    add_finding change "$area" esp.move "ESP mounted at $BOOT_ESP" \
                        "setup remounts it at /boot (eac-setup requires this); the old /boot is backed up and stays untouched underneath."
                    if [ "$ROOT_ENCRYPTED" -eq 1 ]; then
                        add_finding info "$area" esp.kernels-unencrypted "Kernels and initramfs move from the encrypted root to the ESP" \
                            "Normal with Secure Boot: their integrity is protected by signatures, so no secrets may go into the initramfs."
                    fi
                fi ;;
            *)
                add_finding blocker "$area" esp.unusual "ESP mounted at unusual path $BOOT_ESP" ;;
        esac
    fi

    # --- Boot loader ---
    detect_boot_loader
    case "$BOOT_LOADER" in
        systemd-boot)
            add_finding ok "$area" loader.systemd-boot "Booted via systemd-boot"
            if pkg_installed systemd-boot-cachyos-signed; then
                if [ "$BOOT_ESP_READABLE" -eq 1 ]; then
                    if cmp -s -- "$(sysfile "$SD_SIGNED")" "$(sysfile "$BOOT_ESP/EFI/systemd/systemd-bootx64.efi")"; then
                        add_finding ok "$area" loader.cachyos-signed "systemd-boot on the ESP is the CachyOS-signed build"
                    else
                        add_finding warn "$area" loader.not-signed-copy "systemd-boot on the ESP differs from the CachyOS-signed build" \
                            "sudo bootctl --variables=no update (not 'bootctl install')."
                    fi
                else
                    add_finding root "$area" loader.signed-unknown "Cannot compare systemd-boot on the ESP with the signed build"
                fi
            fi ;;
        grub|limine|refind|uki)
            case "$BOOT_LOADER" in
                grub) shown=GRUB ;;
                limine) shown=Limine ;;
                refind) shown=rEFInd ;;
                uki) shown="a unified kernel image started by the firmware" ;;
            esac
            add_finding change "$area" "loader.$BOOT_LOADER" "Booted via $shown" \
                "setup installs the CachyOS-signed systemd-boot as the default; the current boot path stays as a fallback entry (only usable with Secure Boot off)."
            if [ "$BOOT_LOADER" = grub ]; then
                grubcfg=$(sys_cat /etc/default/grub 2>/dev/null || true)
                if grep -qx 'GRUB_ENABLE_CRYPTODISK=y' <<< "$grubcfg"; then
                    add_finding info "$area" loader.grub-cryptodisk "GRUB unlocks an encrypted /boot today" \
                        "After setup the kernels live on the unencrypted ESP, verified by Secure Boot signatures."
                fi
            fi ;;
        shim)
            add_finding blocker "$area" loader.shim "Booted via shim (MOK)" \
                "shim/MOK setups are not supported yet." ;;
        zfsbootmenu)
            add_finding blocker "$area" loader.zfsbootmenu "Booted via ZFSBootMenu" \
                "Not supported: setup boots the EAC kernel through the CachyOS-signed systemd-boot from the ESP at /boot and cannot add it to ZFSBootMenu." ;;
        *)
            if [ -z "$BOOT_ESP" ]; then
                add_finding info "$area" loader.unknown-no-esp "Boot loader not identified (no EFI system partition mounted)"
            elif [ "$BOOT_ESP_READABLE" -eq 1 ]; then
                add_finding blocker "$area" loader.unknown "Could not identify the boot loader"
            else
                add_finding root "$area" loader.unknown-root "Boot loader at the firmware fallback path; identifying it needs root"
            fi ;;
    esac

    if efi_load_bootmgr; then
        for n in $(efi_entry_ids_by_label "Fallback Linux Boot Manager"); do
            fb="$BOOT_ESP/EFI/systemd/systemd-boot-fallbackx64.efi"
            if [ "$BOOT_ESP_READABLE" -eq 1 ]; then
                if [ ! -f "$(sysfile "$fb")" ]; then
                    add_finding warn "$area" loader.stale-fallback "NVRAM entry Boot$n 'Fallback Linux Boot Manager' points to a missing file" \
                        "Created by 'bootctl install'. Remove: sudo efibootmgr -b $n -B"
                fi
            else
                add_finding root "$area" loader.fallback-entry "NVRAM entry Boot$n 'Fallback Linux Boot Manager' (target not checked)"
            fi
        done
    fi

    # --- Initramfs generator ---
    if pkg_installed dracut; then
        if pkg_installed mkinitcpio; then
            add_finding warn "$area" initramfs.both "Both mkinitcpio and dracut are installed" \
                "eac-arch works with mkinitcpio only."
        else
            add_finding blocker "$area" initramfs.dracut "dracut instead of mkinitcpio" \
                "Not supported yet: the EAC kernel package and eac-setup use mkinitcpio."
        fi
    fi
    if vars=$(mkinitcpio_vars); then
        hooks=$(sed -n 's/^HOOKS //p' <<< "$vars")
        add_finding info "$area" initramfs.hooks "mkinitcpio HOOKS: $hooks"
        case " $hooks " in
            *" kms "*)
                if [ "$GPU_NVIDIA" -eq 1 ]; then
                    add_finding warn "$area" initramfs.kms-nouveau "The kms hook packs nouveau and its firmware (~100 MiB per image)" \
                        "With the NVIDIA driver it is not needed; dropping it saves ESP space."
                fi ;;
        esac
    fi
    for preset in "$(sysfile /etc/mkinitcpio.d)"/*.preset; do
        if [ ! -f "$preset" ]; then
            continue
        fi
        name=$(basename "$preset" .preset)
        uki=$(conf_scalar "$preset" default_uki || true)
        image=$(conf_scalar "$preset" default_image || true)
        if [ -n "$uki" ]; then
            add_finding info "$area" "initramfs.preset.$name" "$name: unified kernel image $uki"
        elif [ -n "$image" ]; then
            add_finding info "$area" "initramfs.preset.$name" "$name: kernel + initramfs $image"
        fi
    done

    # --- ESP free space ---
    if [ -z "$BOOT_ESP" ]; then
        return 0
    fi
    avail=$(df_field "$BOOT_ESP" 2 || true)
    size=$(df_field "$BOOT_ESP" 3 || true)
    if [ -z "$avail" ]; then
        add_finding warn "$area" esp.space-unknown "Could not read free space on the ESP"
        return 0
    fi
    # Once the EAC kernel is installed, its kernel and initramfs are on the
    # ESP already and counted as used; only a reserve for updates is needed,
    # and too little of it is a warning, not a reason to refuse setup.
    if pkg_installed linux-cachyos-eac; then
        need=$((32 * 1024 * 1024))
        if [ "$avail" -ge "$need" ]; then
            add_finding ok "$area" esp.space "ESP: $((avail / 1048576)) MiB free of $((size / 1048576)) MiB (EAC kernel installed)"
        else
            add_finding warn "$area" esp.space-tight "ESP: only $((avail / 1048576)) MiB free with the EAC kernel installed" \
                "Kernel updates may fail to write their images. Drop fallback images, or the kms hook with the NVIDIA driver."
        fi
        return 0
    fi
    # The EAC initramfs uses the same hooks, so it is about as large as the
    # biggest current initramfs or UKI. Plus the EAC kernel and a reserve.
    img=0
    if [ "$BOOT_ESP" = /boot ]; then
        if [ "$BOOT_ESP_READABLE" -eq 0 ]; then
            img=""
        fi
    fi
    if [ -n "$img" ]; then
        for f in "$(sysfile /boot)"/initramfs-*.img "$(sysfile "$BOOT_ESP")"/EFI/Linux/*.efi; do
            if [ ! -f "$f" ]; then
                continue
            fi
            case "$f" in
                *-fallback.img|*-fallback.efi) continue ;;
            esac
            s=$(stat -c %s -- "$f")
            if [ "$s" -gt "$img" ]; then
                img=$s
            fi
        done
    fi
    need=0
    if [ "$BOOT_ESP" != /boot ]; then
        # Moving the ESP to /boot puts the current kernels and initramfs there too.
        for f in "$(sysfile /boot)"/vmlinuz-* "$(sysfile /boot)"/initramfs-*.img "$(sysfile /boot)"/*-ucode.img; do
            if [ -f "$f" ]; then
                case "$f" in
                    *-fallback.img) continue ;;
                esac
                need=$((need + $(stat -c %s -- "$f")))
            fi
        done
    fi
    if [ -z "$img" ] || [ "$img" -eq 0 ]; then
        img=$((160 * 1024 * 1024))
        if [ "$BOOT_ESP_READABLE" -eq 0 ]; then
            add_finding root "$area" esp.space-estimate "ESP contents not readable; space need estimated with 160 MiB per initramfs"
        fi
    fi
    need=$(( (need + img + 32 * 1024 * 1024) * 11 / 10 ))
    if [ "$avail" -ge "$need" ]; then
        add_finding ok "$area" esp.space "ESP: $((avail / 1048576)) MiB free of $((size / 1048576)) MiB, about $((need / 1048576)) MiB needed"
    else
        add_finding blocker "$area" esp.space-low "ESP: only $((avail / 1048576)) MiB free, about $((need / 1048576)) MiB needed" \
            "Free space first: drop fallback images, or the kms hook with the NVIDIA driver. Resizing the ESP is out of scope."
    fi
}
