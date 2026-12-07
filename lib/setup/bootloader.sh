# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Setup steps: the CachyOS-signed systemd-boot, the EAC boot entry, entries
# for the normal kernels, loader.conf, and the static verification.
#
# The EAC entry follows the CachyOS wiki (Easy Anti-Cheat, systemd-boot) and
# eac-setup: loader/entries/cachyos-eac.conf, the kernel command line of the
# running system without BOOT_IMAGE= and initrd=, plus the EAC options.
# The EAC kernel and systemd-boot are never signed with the user's own keys.

EAC_ENTRY=/boot/loader/entries/cachyos-eac.conf
EAC_KERNEL=/vmlinuz-linux-cachyos-eac
EAC_INITRD=/initramfs-linux-cachyos-eac.img
EAC_CA=/usr/share/cachyos-eac/cachyos-eac-ca.crt
EAC_REQ=(lockdown=integrity "lsm=landlock,lockdown,yama,integrity,bpf" iommu.passthrough=0
    intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1)
LOADER_CONF=/boot/loader/loader.conf
SETUP_DEFAULT_ENTRY=""

base_cmdline() {
    # base_cmdline <cmdline>: without BOOT_IMAGE=, initrd= and any EAC option
    # (so a second run does not add them twice).
    local tok key r out="" toks=()
    read -r -a toks <<< "$1"
    for tok in "${toks[@]}"; do
        key=${tok%%=*}
        case "$key" in
            BOOT_IMAGE|initrd) continue ;;
        esac
        for r in "${EAC_REQ[@]}"; do
            if [ "$key" = "${r%%=*}" ]; then
                continue 2
            fi
        done
        out="$out $tok"
    done
    printf '%s' "${out# }"
}

eac_cmdline() {
    # eac_cmdline <cmdline>: options line of the EAC entry.
    local base
    base=$(base_cmdline "$1")
    printf '%s %s' "$base" "${EAC_REQ[*]}"
}

cmdline_has_root() {
    case " $1 " in
        *" root="*) return 0 ;;
    esac
    return 1
}

ucode_images() {
    # Microcode images for this CPU that exist in /boot (amd-ucode /
    # intel-ucode), names only. Each boot entry loads them as the first
    # initrd: the kernel applies microcode only from the first early cpio,
    # and with mkinitcpio's microcode hook it is also inside the initramfs,
    # where loading it twice is harmless. Without a known CPU vendor, every
    # image present is listed (the kernel ignores a foreign vendor's one).
    local vendor imgs u
    vendor=$(sys_cat /proc/cpuinfo 2>/dev/null | sed -n 's/^vendor_id[[:space:]]*:[[:space:]]*//p' | head -n1 || true)
    case "$vendor" in
        AuthenticAMD) imgs=amd-ucode.img ;;
        GenuineIntel) imgs=intel-ucode.img ;;
        *) imgs="intel-ucode.img amd-ucode.img" ;;
    esac
    for u in $imgs; do
        if [ -f "$(sysfile "/boot/$u")" ]; then
            printf '%s\n' "$u"
        fi
    done
}

ucode_initrd_lines() {
    local u
    while IFS= read -r u; do
        if [ -n "$u" ]; then
            printf 'initrd  /%s\n' "$u"
        fi
    done < <(ucode_images)
}

setup_bootloader_preflight() {
    local cmdline
    cmdline=$(sys_first_line /proc/cmdline || true)
    if ! cmdline_has_root "$cmdline"; then
        die "no root= option in /proc/cmdline; the boot entries need it" 20
    fi
}

setup_bootloader() {
    local esp_sd esp_fb
    esp_sd="$BOOT_ESP/EFI/systemd/systemd-bootx64.efi"
    esp_fb="$BOOT_ESP/EFI/BOOT/BOOTX64.EFI"
    if [ "$BOOT_LOADER" = systemd-boot ]; then
        # Already systemd-boot: replace the binaries in place. No NVRAM
        # change, no new "Fallback Linux Boot Manager" entry.
        act_copy "$SD_SIGNED" "$esp_sd" 755
        if [ -f "$(sysfile "$esp_fb")" ]; then
            if [ "$(_identify_loader_file "$esp_fb" || true)" = systemd-boot ]; then
                act_copy "$SD_SIGNED" "$esp_fb" 755
            fi
        fi
        ok "systemd-boot on the ESP is the CachyOS-signed build"
        return 0
    fi
    info "Installing the CachyOS-signed systemd-boot as the default boot loader"
    info "The current boot loader keeps its NVRAM entry as a fallback (usable with Secure Boot off)."
    # bootctl prefers the .efi.signed binary when it exists.
    act_run "bootctl remove" bootctl install
}

_entry_for_kernel() {
    # _entry_for_kernel <kernel pkg>: an existing entry file (name) that
    # boots /vmlinuz-<kernel>, if any.
    local f
    for f in "$(sysfile /boot/loader/entries)"/*.conf; do
        if [ ! -f "$f" ]; then
            continue
        fi
        if grep -qE "^[[:space:]]*linux[[:space:]]+/vmlinuz-$1[[:space:]]*$" "$f"; then
            basename -- "$f"
            return 0
        fi
    done
    return 1
}

setup_entries() {
    local cmdline base k preset uki entry first=""
    cmdline=$(sys_first_line /proc/cmdline)
    base=$(base_cmdline "$cmdline")

    info "Writing the EAC boot entry $EAC_ENTRY"
    act_mkdir /boot/loader/entries
    {
        printf 'title   CachyOS (EAC)\nlinux   %s\n' "$EAC_KERNEL"
        ucode_initrd_lines
        printf 'initrd  %s\noptions %s\n' "$EAC_INITRD" "$(eac_cmdline "$cmdline")"
    } | act_write "$EAC_ENTRY" 644
    if [ -z "$(ucode_images)" ]; then
        warn "No CPU microcode image in /boot (amd-ucode / intel-ucode): the EAC boot gets microcode only if the initramfs has it"
    fi

    # Entries for the normal kernels, unless systemd-boot finds them already
    # (an existing entry, or a unified kernel image in EFI/Linux).
    for k in $(pkg_kernels); do
        preset=$(sysfile "/etc/mkinitcpio.d/$k.preset")
        uki=""
        if [ -f "$preset" ]; then
            uki=$(conf_scalar "$preset" default_uki || true)
        fi
        if [ -n "$uki" ]; then
            entry=$(basename -- "$uki")
        elif entry=$(_entry_for_kernel "$k"); then
            :
        else
            entry="arch-$k.conf"
            {
                printf 'title   Arch Linux (%s)\nlinux   /vmlinuz-%s\n' "$k" "$k"
                ucode_initrd_lines
                printf 'initrd  /initramfs-%s.img\noptions %s\n' "$k" "$base"
            } | act_write "/boot/loader/entries/$entry" 644
        fi
        if [ -z "$first" ]; then
            first=$entry
        fi
    done
    SETUP_DEFAULT_ENTRY=$first
    setup_loader_conf
}

setup_loader_conf() {
    # Your normal kernel stays the default; the EAC entry is chosen on demand.
    local conf cur
    if [ -z "$SETUP_DEFAULT_ENTRY" ]; then
        warn "No normal kernel entry found; check $LOADER_CONF by hand"
        return 0
    fi
    if conf=$(sys_cat "$LOADER_CONF"); then
        cur=$(sed -n 's/^[[:space:]]*default[[:space:]]\{1,\}//p' <<< "$conf" | tail -n1)
        case "$cur" in
            '')
                printf '%s\ndefault %s\n' "$conf" "$SETUP_DEFAULT_ENTRY" | act_write "$LOADER_CONF" 644 ;;
            *cachyos-eac*)
                warn "$LOADER_CONF makes the EAC entry the default ($cur); the EAC kernel is meant for one boot at a time" ;;
            *)
                ok "Default boot entry stays $cur" ;;
        esac
    else
        printf 'default %s\ntimeout 3\neditor  no\n' "$SETUP_DEFAULT_ENTRY" | act_write "$LOADER_CONF" 644
    fi
}

setup_verify() {
    # Static verification of the EAC boot path. Prints every problem; rc 1
    # if any. Read-only.
    local bad=0 entry f r sig
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Static verification runs after the real changes (skipped in dry-run)"
        return 0
    fi
    info "Verifying the EAC boot path"
    for f in "$EAC_KERNEL" "$EAC_INITRD"; do
        if [ -f "$(sysfile "/boot$f")" ]; then
            ok "/boot$f exists"
        else
            err "/boot$f is missing"
            bad=1
        fi
    done
    if cmp -s -- "$(sysfile "$SD_SIGNED")" "$(sysfile /boot/EFI/systemd/systemd-bootx64.efi)"; then
        ok "systemd-boot on the ESP is the CachyOS-signed build"
    else
        err "/boot/EFI/systemd/systemd-bootx64.efi is not the CachyOS-signed build"
        bad=1
    fi
    if entry=$(sys_cat "$EAC_ENTRY"); then
        while IFS= read -r f; do
            if [ ! -f "$(sysfile "/boot$f")" ]; then
                err "$EAC_ENTRY loads /boot$f, which is missing"
                bad=1
            fi
        done < <(sed -n 's/^initrd[[:space:]]\{1,\}//p' <<< "$entry")
        for r in "${EAC_REQ[@]}"; do
            case " $(sed -n 's/^options //p' <<< "$entry") " in
                *" $r "*) ;;
                *) err "$EAC_ENTRY lacks $r"; bad=1 ;;
            esac
        done
        if ! cmdline_has_root "$(sed -n 's/^options //p' <<< "$entry")"; then
            err "$EAC_ENTRY has no root= option"
            bad=1
        fi
    else
        err "$EAC_ENTRY is missing"
        bad=1
    fi
    if have_cmd sbverify; then
        for f in "/boot$EAC_KERNEL" /boot/EFI/systemd/systemd-bootx64.efi; do
            if sig=$(cmd_output sbverify --cert "$EAC_CA" "$f" 2>&1); then
                ok "$f is signed by the CachyOS EAC CA"
            else
                err "$f: signature not verified against the CachyOS EAC CA (${sig##*$'\n'})"
                bad=1
            fi
        done
    else
        err "sbverify (sbsigntools) not found"
        bad=1
    fi
    return "$bad"
}
