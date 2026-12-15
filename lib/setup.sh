# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch setup`: the migration, in three runs with a reboot in between.
# Each run resumes from $EAC_ARCH_STATE_DIR/state.
#
# Phase 1 (before the firmware visit):
#   detect (the same detectors as check), refuse unsupported machines, show
#   the plan, ask once; backups; separate pacman config with [cachyos], the
#   CachyOS key, database sync and version pins (stop if CachyOS has not
#   caught up with Arch); ESP at /boot; EAC packages in one full-upgrade
#   transaction; CachyOS-signed systemd-boot, EAC entry, normal entries,
#   loader.conf; static verification; firmware instructions.
# Firmware visit (you): clear the Secure Boot keys and enable Secure Boot.
# Phase 2 (booted via systemd-boot, firmware in Setup Mode): your own keys
#   + Microsoft + the CachyOS EAC CA, normal kernels signed, verification.
# Finish (after a reboot into the normal kernel): Secure Boot enforced.
#
# Every change goes through lib/actions.sh (dry-run, journal, backups).
#
# Exit codes: 0 done (this run), 1 error, 2 usage, 4 declined,
# 5 verification failed, 6 waiting for you (firmware visit or reboot),
# 7 consent needed: kernels would lose their NVIDIA driver and there is no
# terminal to ask (pass --accept-kernels-without-nvidia; nothing changed),
# 20 unsupported machine, 21 waiting for CachyOS (version pins do not match,
# or a module the machine needs, linux-cachyos-eac-zfs, -r8125 or
# -nvidia-580xx, is missing from [cachyos] or does not fit; nothing was
# installed).

# shellcheck source=check.sh
. "$EAC_ARCH_LIB/check.sh"
# shellcheck source=actions.sh
. "$EAC_ARCH_LIB/actions.sh"
# shellcheck source=setup/esp.sh
. "$EAC_ARCH_LIB/setup/esp.sh"
# shellcheck source=setup/pacman.sh
. "$EAC_ARCH_LIB/setup/pacman.sh"
# shellcheck source=setup/bootloader.sh
. "$EAC_ARCH_LIB/setup/bootloader.sh"
# shellcheck source=setup/firmware.sh
. "$EAC_ARCH_LIB/setup/firmware.sh"
# shellcheck source=setup/keys.sh
. "$EAC_ARCH_LIB/setup/keys.sh"

setup_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] setup [--accept-kernels-without-nvidia]

Migrates to the EAC boot in three runs; each run continues where the last
one stopped. Needs root, except with --dry-run.

  1st run   backups, a separate pacman config with [cachyos], the EAC
            packages, the CachyOS-signed systemd-boot with a CachyOS (EAC)
            boot entry, verification, steps for the firmware visit
  firmware  you clear the Secure Boot keys and enable Secure Boot
  2nd run   enrolls your keys + Microsoft + the CachyOS EAC CA, signs your
            normal kernel, verifies
  3rd run   after a reboot: confirms Secure Boot is enforced

Each run asks once, then runs. Journal and backups: /var/lib/eac-arch.

  --accept-kernels-without-nvidia
            Agree in advance that kernels without a precompiled NVIDIA
            module (for example linux-zen, or every Arch kernel on a 580xx
            GPU) boot without the NVIDIA driver once the NVIDIA DKMS package
            is replaced. Without it, setup asks; with no terminal, it stops
            (exit code 7) before changing anything.

Exit codes: 0 done, 4 declined, 5 verification failed, 6 waiting for you
(firmware visit or reboot), 7 consent needed (no terminal to ask, see
--accept-kernels-without-nvidia), 20 unsupported, 21 waiting for CachyOS to rebuild
against the current Arch packages, or to provide a module this machine needs
(linux-cachyos-eac-zfs, linux-cachyos-eac-r8125,
linux-cachyos-eac-nvidia-580xx); nothing is installed.
EOF
}

setup_detect() {
    # Same detection as check, quietly. Never downloads as root: the pins are
    # checked against the databases pacman syncs in step 4.
    SYNCDB_OFFLINE=1
    detect_system
    detect_firmware
    if [ "$FW_UEFI" -eq 1 ]; then
        detect_platform
        pkgs_load
        detect_gpu
        detect_fixes
        detect_crypto
        detect_boot
        detect_modules
        detect_packages
        detect_state
    fi
}

setup_show_plan() {
    local f level rest message
    printf '\n%s\n' "$(_c 1 'What setup changes')"
    for f in "${FINDINGS[@]}"; do
        level=${f%%$'\t'*}; rest=${f#*$'\t'}
        rest=${rest#*$'\t'}
        rest=${rest#*$'\t'}
        message=${rest%%$'\t'*}
        case "$level" in
            change|warn|consent) printf '  %s %s\n' "$(_level_tag "$level")" "$message" ;;
        esac
    done
    cat <<EOF

Steps:
  1. Back up pacman, fstab, mkinitcpio and boot loader files, the ESP loader
     files and the Secure Boot variables to $EAC_ARCH_STATE_DIR/backup.
  2. Add [cachyos] in a separate config ($EAC_PACMAN_CONF), import and
     locally sign the CachyOS key, add IgnorePkg for the EAC packages to
     /etc/pacman.conf, and compare the version pins (in a private copy of the
     package databases; /var/lib/pacman/sync is only synced in step 4).
EOF
    if [ "$BOOT_ESP" != /boot ]; then
        printf '  3. Mount the ESP at /boot instead of %s (fstab entry changed).\n' "$BOOT_ESP"
    else
        printf '  3. ESP already at /boot: nothing to do.\n'
    fi
    setup_package_list
    cat <<EOF
  4. Upgrade the system and install: ${SETUP_PACKAGES[*]}
EOF
    if [ "${#SETUP_REPLACED[@]}" -gt 0 ]; then
        printf '     replacing %s in the same transaction (pacman asks; answer y)\n' "${SETUP_REPLACED[*]}"
    fi
    if nvidia_580xx_dkms_replaced; then
        printf '     NVIDIA 580xx: %s replaces %s (they conflict), in the\n' "$NVIDIA_580XX_EAC_MODULE" "$(nvidia_580xx_dkms_pkgs | tr '\n' ' ' | sed 's/ $//')"
        printf '     same transaction; nvidia-580xx-utils stays. No precompiled 580xx module exists\n'
        printf '     for your other kernels: they boot without the NVIDIA driver afterwards.\n'
    fi
    if nvidia_580xx_on_turing; then
        printf '     NVIDIA 580xx on Turing or newer: %s is built for the current\n' "$NVIDIA_OPEN_EAC_MODULE"
        printf '     driver (nvidia-utils), not for 580xx. %s and the installed 580xx\n' "$(nvidia_580xx_dkms_pkgs | tr '\n' ' ' | sed 's/ $//')"
        printf '     user-space packages are replaced in the same transaction.\n'
    fi
    if [ "$ZFS_IN_USE" -eq 1 ]; then
        printf '     ZFS: %s is included because ZFS is in use.\n' "$ZFS_EAC_MODULE"
        printf '     Detected by: %s.\n' "$ZFS_SIGNALS"
        if [ "$ZFS_ROOT" -eq 1 ]; then
            printf '     The root file system is on ZFS: the EAC kernel does not boot without it.\n'
        fi
        printf '     If [cachyos] does not provide it, setup stops before installing anything.\n'
    fi
    if [ "$R8125_IN_USE" -eq 1 ]; then
        printf '     r8125: %s is included because the out-of-tree r8125 driver is in use.\n' "$R8125_EAC_MODULE"
        printf '     Detected by: %s.\n' "$R8125_SIGNALS"
        printf '     Warning: without it the EAC boot may have no wired network (Realtek RTL8125).\n'
        printf '     If [cachyos] does not provide it, setup stops before installing anything.\n'
    fi
    cat <<EOF
  5. Install the CachyOS-signed systemd-boot and the boot entry
     "CachyOS (EAC)". Your normal kernel stays the default entry.
  6. Verify, then show the steps for the firmware visit.

Nothing touches the Secure Boot keys in this phase.
EOF
}

setup_backups() {
    local p
    info "Backups in $ACT_BACKUP_DIR"
    for p in /etc/pacman.conf /etc/fstab /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d \
        /etc/mkinitcpio.d /etc/default/grub /etc/kernel/cmdline \
        "$BOOT_ESP/loader" "$BOOT_ESP/EFI/systemd" "$BOOT_ESP/EFI/BOOT"; do
        act_backup "$p"
    done
    for p in PK KEK db dbx; do
        act_backup "$(efivar_path "$p" "$(_efi_guid_for "$p")")"
    done
    if have_cmd efibootmgr; then
        if efi_load_bootmgr; then
            printf '%s\n' "$EFIBOOTMGR_OUT" | act_write "$ACT_BACKUP_DIR/efibootmgr.txt" 600
        fi
    fi
    sys_cat /proc/cmdline | act_write "$ACT_BACKUP_DIR/cmdline.txt" 600
}

_efi_guid_for() {
    case "$1" in
        db|dbx) printf '%s' "$EFI_IMAGE_SECURITY_GUID" ;;
        *) printf '%s' "$EFI_GLOBAL_GUID" ;;
    esac
}

setup_pins_skip() {
    # In a dry run the key import did not happen; without the key, pacman
    # cannot verify the [cachyos] database.
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        return 1
    fi
    if cmd_output pacman-key --list-keys "$CACHYOS_KEY" >/dev/null 2>&1; then
        return 1
    fi
    return 0
}

setup_need_root() {
    if is_root; then
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        err "setup changes the boot chain and needs root: sudo eac-arch setup"
        msg "To see the plan without changing anything: eac-arch --dry-run setup"
        return 1
    fi
    warn "Not root: some files cannot be read, so the plan may be incomplete"
}

setup_refuse_blockers() {
    if [ "$(count_level blocker)" -gt 0 ]; then
        render_human "${CHECK_AREAS[@]}"
        err "setup refuses to run on this machine (see [STOP] above)."
        return 20
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        if [ "$(count_level root)" -gt 0 ]; then
            err "some checks could not run although setup runs as root; see eac-arch check"
            return 1
        fi
    fi
}

# --accept-kernels-without-nvidia (setup, update)
EAC_ARCH_ACCEPT_NO_NVIDIA=0

nvidia_kernels_consent() {
    # nvidia_kernels_consent <command> <kernels, space separated>: consent
    # for kernels that lose their NVIDIA driver when the transaction replaces
    # the NVIDIA DKMS package. Returns 0 to go on, 4 when declined, 7 when no
    # one can be asked and the flag is missing. Changes nothing.
    local cmd=$1 kernels=$2 list
    if [ -z "$kernels" ]; then
        return 0
    fi
    list=${kernels// /, }
    printf '\n%s These kernels lose their NVIDIA driver: %s\n' "$(_level_tag consent)" "$list"
    printf '       No precompiled NVIDIA module exists for them once the NVIDIA DKMS package is\n'
    printf '       replaced: they still boot, but without the NVIDIA driver (no NVIDIA graphics).\n'
    if [ "$EAC_ARCH_ACCEPT_NO_NVIDIA" -eq 1 ]; then
        info "Accepted with $NVIDIA_ACCEPT_FLAG"
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        msg "Dry run: consent would be required. The real run asks; without a terminal it stops"
        msg "(exit code 7) unless you pass $NVIDIA_ACCEPT_FLAG."
        return 0
    fi
    if ! is_interactive; then
        err "$cmd needs your consent for this and there is no terminal to ask; nothing was changed."
        msg "Run it in a terminal, or agree in advance: sudo eac-arch $cmd $NVIDIA_ACCEPT_FLAG"
        return 7
    fi
    if ! confirm "Leave $list without the NVIDIA driver?" accept; then
        msg "Nothing was changed."
        return 4
    fi
}

cmd_setup() {
    local phase
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            --accept-kernels-without-nvidia) EAC_ARCH_ACCEPT_NO_NVIDIA=1 ;;
            -h|--help) setup_usage; return 0 ;;
            *) err "setup: unknown argument: $1"; setup_usage >&2; return 2 ;;
        esac
        shift
    done
    if ! setup_need_root; then
        return 1
    fi
    trap syncdb_cleanup EXIT
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Dry run: shows every change, changes nothing"
    fi

    # Resumes where the last run stopped.
    phase=$(state_get phase)
    case "$phase" in
        ''|1-running) setup_phase1 ;;
        1-done|2-running) setup_phase2 ;;
        2-done) setup_finish ;;
        complete)
            ok "Setup is complete."
            setup_eac_hint ;;
        *) die "unknown setup state '$phase' in $EAC_ARCH_STATE_DIR/state" 1 ;;
    esac
}

setup_phase1() {
    local rc=0
    info "eac-arch setup, phase 1"
    setup_detect
    cachyos_record_load
    cachyos_record_drop_local

    if [ "$EAC_ARCH_STATE" = set-up ]; then
        ok "The EAC boot is already set up; nothing to do."
        return 0
    fi
    setup_refuse_blockers || rc=$?
    if [ "$rc" -ne 0 ]; then
        return "$rc"
    fi
    setup_pacman_preflight
    setup_esp_preflight
    setup_bootloader_preflight

    setup_show_plan
    nvidia_kernels_consent setup "${GPU_KERNELS_WITHOUT_NVIDIA:-}" || rc=$?
    if [ "$rc" -ne 0 ]; then
        return "$rc"
    fi
    printf '\nHave a backup and a USB stick with the Arch ISO ready before you continue.\n'
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        if ! confirm "Run phase 1 now?" setup; then
            msg "Nothing was changed."
            return 4
        fi
    fi

    act_begin phase1
    act_state phase 1-running
    setup_backups

    setup_pacman_config
    setup_pacman_key
    if setup_pins_skip; then
        warn "Dry run: the CachyOS key is not in the keyring yet, so the version pins are checked in the real run"
    elif ! pins_check; then
        err "The EAC packages do not fit the Arch packages yet; nothing was installed."
        pins_explain
        msg "So far only backups, $EAC_PACMAN_CONF, the CachyOS key and the IgnorePkg block were added."
        return 21
    fi

    setup_esp
    setup_packages
    setup_bootloader
    setup_entries

    if ! setup_verify; then
        err "Verification failed: do not go to the firmware setup. Your previous boot path is unchanged."
        msg "Journal: $EAC_ARCH_STATE_DIR/journal; backups: $ACT_BACKUP_DIR"
        return 5
    fi

    act_state phase 1-done
    act_note "phase 1 done"
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        ok "Dry run finished: this is the full plan of phase 1; nothing was changed."
    else
        ok "Phase 1 done."
    fi
    setup_firmware_guide
}

setup_phase2() {
    local rc=0
    info "eac-arch setup, phase 2: Secure Boot keys"
    setup_detect
    setup_refuse_blockers || rc=$?
    if [ "$rc" -ne 0 ]; then
        return "$rc"
    fi
    setup_keys_preflight
    setup_keys_plan
    printf '\nAfterwards, with Secure Boot enabled, only signed boot files run: your signed normal\n'
    printf 'kernel, the CachyOS EAC kernel and systemd-boot. Unsigned loaders (an old GRUB) need\n'
    printf 'Secure Boot off.\n'
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        if ! confirm "Enroll the keys now?" enroll; then
            msg "Nothing was changed."
            return 4
        fi
    fi

    act_begin phase2
    act_state phase 2-running
    setup_keys
    if ! setup_keys_verify; then
        err "Verification failed: do not reboot with Secure Boot enabled (turn it off in the firmware first)."
        msg "Journal: $EAC_ARCH_STATE_DIR/journal; backups: $ACT_BACKUP_DIR"
        return 5
    fi
    act_state phase 2-done
    act_note "phase 2 done"
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        ok "Dry run finished: this is the full plan of phase 2; nothing was changed."
    else
        ok "Phase 2 done."
    fi
    printf '\nNext: reboot into the firmware setup and make sure Secure Boot is Enabled (some\n'
    printf 'firmware turns it off when the keys are reset), then boot your normal kernel (the\n'
    printf 'default entry) and run once more:\n'
    printf '  sudo eac-arch setup\n'
    printf 'If the normal kernel does not boot: turn Secure Boot off in the firmware and run\n'
    printf 'eac-arch check.\n'
}

setup_finish() {
    info "eac-arch setup: checking the normal boot with Secure Boot"
    setup_detect
    if ! setup_finish_check; then
        err "Not finished yet; fix the items above and run setup again."
        return 6
    fi
    act_begin finish
    act_state phase complete
    act_note "setup complete"
    if [ "$(efivar_size dbx "$EFI_IMAGE_SECURITY_GUID")" -eq 0 ]; then
        warn "dbx (revoked signatures) is empty after clearing the keys. Restore it: fwupdmgr refresh && fwupdmgr update"
    fi
    ok "Setup is complete. Your normal kernel stays the default boot entry."
    fix_offer
    setup_eac_hint
}

setup_eac_hint() {
    printf 'To play: boot the EAC kernel for one boot, by choosing "CachyOS (EAC)" in the boot\n'
    printf 'menu or with: systemctl reboot --boot-loader-entry=cachyos-eac.conf\n'
}
