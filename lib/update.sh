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
# Exit codes: 0 updated, 1 error, 2 usage, 4 declined, 5 verification
# failed after the update, 7 consent needed (the update would replace an
# NVIDIA DKMS package installed again since setup, kernels would lose their
# NVIDIA driver, and there is no terminal to ask; nothing changed),
# 20 the installed NVIDIA driver cannot be handled (for example the current
# branch on a Maxwell to Volta GPU; nothing changed), 21 waiting for CachyOS
# (pins do not match, or a needed EAC module such as linux-cachyos-eac-zfs,
# -r8125 or -nvidia-580xx is missing; nothing changed).

# shellcheck source=setup.sh
. "$EAC_ARCH_LIB/setup.sh"

update_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] update [--accept-kernels-without-nvidia]

Updates Arch and the EAC packages in one pacman transaction. First checks,
without touching the system's package databases, that the EAC packages fit
the current Arch versions; if CachyOS has not rebuilt them yet, it says so
and changes nothing. Needs root.

  --accept-kernels-without-nvidia
            Agree in advance that kernels without a precompiled NVIDIA module
            boot without the NVIDIA driver when the update replaces an NVIDIA
            DKMS package installed again after setup (nvidia-open-dkms,
            nvidia-580xx-dkms, ...) with the EAC NVIDIA module. Without it,
            update asks; with no terminal, it stops (exit code 7) before
            changing anything.

Exit codes: 0 updated, 4 declined, 5 verification failed after the update,
7 consent needed (no terminal to ask, see --accept-kernels-without-nvidia),
20 the installed NVIDIA driver cannot be handled (see the message; nothing
changed), 21 waiting for CachyOS (pins do not match, or a needed EAC module such as
linux-cachyos-eac-zfs, linux-cachyos-eac-r8125 or
linux-cachyos-eac-nvidia-580xx is missing; nothing changed).
EOF
}

update_gpu_supported() {
    # rc 1 (after explaining) when detect_gpu found a blocker: an NVIDIA
    # driver setup would refuse, installed since setup. Nothing changed.
    local f level area
    for f in "${FINDINGS[@]}"; do
        level=${f%%$'\t'*}
        area=${f#*$'\t'}
        area=${area%%$'\t'*}
        if [ "$level" = blocker ]; then
            if [ "$area" = gpu ]; then
                render_human gpu
                err "update cannot go on with this NVIDIA driver (see [STOP] above); nothing was changed."
                return 1
            fi
        fi
    done
    return 0
}

cmd_update() {
    local conf foreign eac_conf p rc=0
    local -a extra=() modules=() ignore=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            --accept-kernels-without-nvidia) EAC_ARCH_ACCEPT_NO_NVIDIA=1 ;;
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
    # The NVIDIA DKMS package (nvidia-open-dkms, nvidia-580xx-dkms,
    # nvidia-580xx-open-dkms, or a closed one on Turing and newer) may have
    # been installed again since setup and taken the place of the EAC NVIDIA
    # module (NVIDIA-MODULE). The module comes back and replaces it in the
    # same transaction, with the same plan as setup (nvidia_plan: precompiled
    # open modules for linux / linux-lts, the 580xx user space swapped on
    # Turing), after the same consent for the kernels that lose their NVIDIA
    # driver.
    detect_gpu
    if ! update_gpu_supported; then
        return 20
    fi
    if [ -n "$GPU_EAC_MODULE" ]; then
        nvidia_plan
        if ! pkg_installed "$GPU_EAC_MODULE"; then
            info "NVIDIA GPU: installing $GPU_EAC_MODULE in the same transaction"
            modules+=("$GPU_EAC_MODULE")
        fi
        if [ "${#NV_REPLACED[@]}" -gt 0 ]; then
            modules+=("${NV_PACKAGES[@]}")
            for p in "${NV_REPLACED[@]}"; do
                info "Replaced in the same transaction: $p (conflicts with $GPU_EAC_MODULE). Pacman asks \"Remove ...? [y/N]\": answer y. Answering n cancels the whole transaction; nothing changes."
                ignore+=(--ignore "$p")
            done
            nvidia_kernels_consent update "$GPU_KERNELS_WITHOUT_NVIDIA" || rc=$?
            if [ "$rc" -ne 0 ]; then
                return "$rc"
            fi
        fi
    fi
    if [ "${#modules[@]}" -gt 0 ]; then
        extra=(--needed "${ignore[@]}" "${modules[@]}")
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Dry run: checks the pins, shows the changes, changes nothing"
    fi

    # The config follows /etc/pacman.conf and the current AUR packages;
    # packages installed from [cachyos] are upgraded, not ignored.
    cachyos_record_load
    cachyos_record_drop_local
    conf=$(sys_cat /etc/pacman.conf)
    foreign=$(cmd_output pacman -Qqm 2>/dev/null | tr '\n' ' ' || true)
    if ! eac_conf=$(pacman_eac_conf "$conf" "$foreign"); then
        err "/etc/pacman.conf has no [options] section, or an eac-arch block without its end marker ($EAC_MARK_END); nothing was changed."
        return 1
    fi
    act_begin update
    printf '%s\n' "$eac_conf" | act_write "$EAC_PACMAN_CONF" 644

    if ! pins_sync; then
        err "The EAC packages do not fit the Arch packages; nothing was updated."
        pins_explain
        return 21
    fi
    # Set up by an eac-arch without the record of packages installed from
    # [cachyos]: infer them, conservatively, and leave them out of the
    # IgnorePkg of the eac-arch config, so they are upgraded with the EAC
    # packages that pin them.
    cachyos_infer_legacy
    if [ -n "$CACHYOS_INFERRED" ]; then
        printf '%s\n' "$(pacman_eac_conf "$conf" "$foreign")" | act_write "$EAC_PACMAN_CONF" 644
    fi
    if ! pins_verify; then
        err "The EAC packages do not fit the Arch packages; nothing was updated."
        pins_explain
        cachyos_unsure_explain
        return 21
    fi
    if [ -n "$CACHYOS_UNSURE" ]; then
        cachyos_unsure_explain
    elif [ "$CACHYOS_RECORD_PRESENT" -eq 0 ]; then
        # Word splitting is intended: one argument per package.
        # shellcheck disable=SC2086
        cachyos_record_write $CACHYOS_INFERRED
    fi
    # The IgnorePkg block from an older eac-arch may list fewer EAC packages.
    # Only after the pins fit: a refused update leaves /etc/pacman.conf alone.
    pacman_refresh_ignore

    info "Updating Arch and the EAC packages in one transaction"
    act_run - pacman --config "$EAC_PACMAN_CONF" -Syu "${extra[@]}"
    cachyos_record_transaction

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
