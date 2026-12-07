# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch setup`, phase 1: everything up to the firmware visit.
#
#   1. detect (the same detectors as check) and refuse unsupported machines
#   2. show the plan, ask once
#   3. backups
#   4. separate pacman config with [cachyos], CachyOS key, database sync,
#      version pins (stop here if CachyOS has not caught up with Arch)
#   5. ESP at /boot
#   6. EAC packages (and NVIDIA replacements) in one full-upgrade transaction
#   7. CachyOS-signed systemd-boot, EAC entry, normal entries, loader.conf
#   8. static verification
#   9. firmware instructions
#
# Every change goes through lib/actions.sh (dry-run, journal, backups).
# Phase 2 (key enrollment after the firmware visit) is not implemented yet.
#
# Exit codes: 0 phase 1 done, 1 error, 2 usage, 3 not implemented (phase 2),
# 4 declined, 5 verification failed, 20 unsupported machine,
# 21 waiting for CachyOS (version pins do not match yet).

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

setup_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] setup

Phase 1 of the migration to the EAC boot: backups, a separate pacman config
with [cachyos], the EAC packages, the CachyOS-signed systemd-boot with a
CachyOS (EAC) boot entry, a static verification, and the steps for the
firmware visit. Asks once, then runs. Needs root, except with --dry-run.

Journal and backups: /var/lib/eac-arch (used by rollback later).

Exit codes: 0 done, 4 declined, 5 verification failed, 20 unsupported,
21 waiting for CachyOS to rebuild against the current Arch packages.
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
            change|warn) printf '  %s %s\n' "$(_level_tag "$level")" "$message" ;;
        esac
    done
    cat <<EOF

Steps:
  1. Back up pacman, fstab, mkinitcpio and boot loader files, the ESP loader
     files and the Secure Boot variables to $EAC_ARCH_STATE_DIR/backup.
  2. Add [cachyos] in a separate config ($EAC_PACMAN_CONF), import and
     locally sign the CachyOS key, add IgnorePkg for the EAC packages to
     /etc/pacman.conf, sync the databases and compare the version pins.
EOF
    if [ "$BOOT_ESP" != /boot ]; then
        printf '  3. Mount the ESP at /boot instead of %s (fstab entry changed).\n' "$BOOT_ESP"
    else
        printf '  3. ESP already at /boot: nothing to do.\n'
    fi
    setup_package_list
    cat <<EOF
  4. Upgrade the system and install: ${SETUP_PACKAGES[*]}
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

cmd_setup() {
    local phase
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            -h|--help) setup_usage; return 0 ;;
            *) err "setup: unknown argument: $1"; setup_usage >&2; return 2 ;;
        esac
        shift
    done

    phase=$(state_get phase)
    case "$phase" in
        1-done)
            msg "Phase 1 is done. Phase 2 (key enrollment after the firmware visit) is not implemented yet."
            msg "The firmware steps are in $EAC_ARCH_STATE_DIR/firmware-steps.txt."
            return 3 ;;
    esac

    if ! is_root; then
        if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
            err "setup changes the boot chain and needs root: sudo eac-arch setup"
            msg "To see the plan without changing anything: eac-arch --dry-run setup"
            return 1
        fi
        warn "Not root: some files cannot be read, so the plan may be incomplete"
    fi

    trap syncdb_cleanup EXIT
    info "eac-arch setup, phase 1"
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Dry run: shows every change, changes nothing"
    fi
    setup_detect

    if [ "$EAC_ARCH_STATE" = set-up ]; then
        ok "The EAC boot is already set up; nothing to do."
        return 0
    fi
    if [ "$(count_level blocker)" -gt 0 ]; then
        render_human "${CHECK_AREAS[@]}"
        err "setup refuses to run on this machine (see [STOP] above)."
        return 20
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        if [ "$(count_level root)" -gt 0 ]; then
            die "some checks could not run although setup runs as root; see eac-arch check" 1
        fi
    fi
    setup_pacman_preflight
    setup_esp_preflight
    setup_bootloader_preflight

    setup_show_plan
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
    setup_pacman_sync
    if ! setup_pins_ok; then
        err "CachyOS has not rebuilt the EAC packages for the current Arch versions yet."
        msg "Wait (usually a few days) and run setup again. Never force it (-dd, --overwrite)."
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
    printf '\n%s\n' "$(_c '1;33' 'Phase 2 (key enrollment) is not implemented yet. Until it is, wait with the firmware visit,')"
    printf '%s\n' "$(_c '1;33' 'or follow the CachyOS wiki (Easy Anti-Cheat) for the enrollment by hand.')"
    return 0
}
