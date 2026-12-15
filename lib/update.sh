# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch update`: updates Arch and the EAC packages in one pacman
# transaction, through the eac-arch pacman config (/etc/eac-arch/pacman.conf).
#
# The version pins of the EAC packages are checked first, against private
# copies of the databases (pins_check in setup/pacman.sh). Only when every
# pin matches does `pacman -Syu` run, once. It never forces
# (no -dd, no --overwrite); if the repositories change in between, pacman
# refuses the transaction on its own.
#
# Exit codes: 0 updated, 1 error, 2 usage, 5 verification failed after the
# update, 21 waiting for CachyOS (pins do not match, or a needed EAC module
# such as linux-cachyos-eac-zfs, -r8125 or -nvidia-580xx is missing; nothing
# changed).

# shellcheck source=setup.sh
. "$EAC_ARCH_LIB/setup.sh"

update_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] update

Updates Arch and the EAC packages in one pacman transaction. First checks,
without touching the system's package databases, that the EAC packages fit
the current Arch versions; if CachyOS has not rebuilt them yet, it says so
and changes nothing. Needs root.

Exit codes: 0 updated, 5 verification failed after the update,
21 waiting for CachyOS (pins do not match, or a needed EAC module such as
linux-cachyos-eac-zfs, linux-cachyos-eac-r8125 or
linux-cachyos-eac-nvidia-580xx is missing; nothing changed).
EOF
}

cmd_update() {
    local conf foreign
    local -a extra=() modules=() ignore=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            -h|--help) update_usage; return 0 ;;
            *) err "update: unknown argument: $1"; update_usage >&2; return 2 ;;
        esac
        shift
    done
    if ! is_root; then
        err "update needs root (pacman): sudo eac-arch update"
        return 1
    fi
    pkgs_load
    if ! pkg_installed linux-cachyos-eac; then
        err "The EAC packages are not installed; run sudo eac-arch setup first."
        return 1
    fi
    if [ ! -f "$(sysfile "$EAC_PACMAN_CONF")" ]; then
        err "$EAC_PACMAN_CONF is missing; run sudo eac-arch setup first."
        return 1
    fi
    info "eac-arch update"
    # ZFS or r8125 may have been added since setup: the signed EAC modules go
    # into the same transaction (pins_check stops if [cachyos] lacks them).
    detect_zfs
    if [ "$ZFS_IN_USE" -eq 1 ]; then
        if ! pkg_installed "$ZFS_EAC_MODULE"; then
            info "ZFS in use ($ZFS_SIGNALS): installing $ZFS_EAC_MODULE in the same transaction"
            modules+=("$ZFS_EAC_MODULE")
        fi
    fi
    detect_r8125
    if [ "$R8125_IN_USE" -eq 1 ]; then
        if ! pkg_installed "$R8125_EAC_MODULE"; then
            info "r8125 in use ($R8125_SIGNALS): installing $R8125_EAC_MODULE in the same transaction"
            modules+=("$R8125_EAC_MODULE")
        fi
    fi
    # Maxwell to Volta: nvidia-580xx-dkms (re)installed since setup took the
    # place of the EAC 580xx module (NVIDIA-MODULE). The module comes back and
    # replaces it in the same transaction, as in setup. Only the 580xx module
    # is handled here: for other GPUs update keeps what is installed.
    detect_gpu
    if [ "$GPU_EAC_MODULE" = "$NVIDIA_580XX_EAC_MODULE" ]; then
        if ! pkg_installed "$NVIDIA_580XX_EAC_MODULE"; then
            info "NVIDIA 580xx GPU: installing $NVIDIA_580XX_EAC_MODULE in the same transaction"
            modules+=("$NVIDIA_580XX_EAC_MODULE")
        fi
        if nvidia_580xx_dkms_replaced; then
            info "Replaced in the same transaction: nvidia-580xx-dkms (conflicts with $NVIDIA_580XX_EAC_MODULE). Pacman asks \"Remove ...? [y/N]\": answer y. Answering n cancels the whole transaction; nothing changes."
            ignore=(--ignore nvidia-580xx-dkms)
        fi
    else
        GPU_EAC_MODULE=""
    fi
    if [ "${#modules[@]}" -gt 0 ]; then
        extra=(--needed "${ignore[@]}" "${modules[@]}")
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Dry run: checks the pins, shows the changes, changes nothing"
    fi

    # The config follows /etc/pacman.conf and the current AUR packages.
    act_begin update
    conf=$(sys_cat /etc/pacman.conf)
    foreign=$(cmd_output pacman -Qqm 2>/dev/null | tr '\n' ' ' || true)
    pacman_eac_conf "$conf" "$foreign" | act_write "$EAC_PACMAN_CONF" 644
    # The IgnorePkg block from an older eac-arch may list fewer EAC packages.
    pacman_refresh_ignore

    if ! pins_check; then
        err "The EAC packages do not fit the Arch packages; nothing was updated."
        pins_explain
        return 21
    fi

    info "Updating Arch and the EAC packages in one transaction"
    act_run - pacman --config "$EAC_PACMAN_CONF" -Syu "${extra[@]}"

    # A new systemd-boot-cachyos-signed only lands in /usr; copy it to the ESP.
    BOOT_LOADER=systemd-boot
    BOOT_ESP=/boot
    setup_bootloader
    if ! setup_verify; then
        err "The EAC boot path did not verify after the update; do not boot the EAC entry until it does."
        return 5
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        ok "Dry run finished: nothing was changed."
    else
        ok "Updated."
    fi
}
