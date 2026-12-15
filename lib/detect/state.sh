# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: is the EAC boot already set up on this machine?
# Runs last; uses what the other detectors found.

detect_state() {
    local area=state missing="" p kernel

    for p in linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key; do
        if ! pkg_installed "$p"; then
            missing="$missing $p"
        fi
    done
    if [ "${GPU_EAC_MODULE:-}" = linux-cachyos-eac-nvidia-open ]; then
        if ! pkg_installed linux-cachyos-eac-nvidia-open; then
            missing="$missing linux-cachyos-eac-nvidia-open"
        fi
    fi
    if [ "${GPU_EAC_MODULE:-}" = "$NVIDIA_580XX_EAC_MODULE" ]; then
        if ! pkg_installed "$NVIDIA_580XX_EAC_MODULE"; then
            missing="$missing $NVIDIA_580XX_EAC_MODULE"
        fi
    fi

    if [ "${ZFS_IN_USE:-0}" -eq 1 ]; then
        if ! pkg_installed "$ZFS_EAC_MODULE"; then
            missing="$missing $ZFS_EAC_MODULE"
        fi
    fi

    if [ "${R8125_IN_USE:-0}" -eq 1 ]; then
        if ! pkg_installed "$R8125_EAC_MODULE"; then
            missing="$missing $R8125_EAC_MODULE"
        fi
    fi

    if [ -n "$missing" ]; then
        if pkg_installed linux-cachyos-eac; then
            add_finding warn "$area" state.partial "EAC packages partly installed; missing:$missing"
        fi
        return 0
    fi
    if [ "$FW_SECURE_BOOT" != 1 ]; then
        add_finding info "$area" state.no-sb "EAC packages installed, but Secure Boot is not enforced yet"
        return 0
    fi
    if [ "$FW_EAC_CA_IN_DB" -ne 1 ]; then
        add_finding warn "$area" state.no-ca "EAC packages installed, but the CachyOS EAC CA is not in db"
        return 0
    fi
    if [ "$BOOT_LOADER" != systemd-boot ]; then
        add_finding warn "$area" state.loader "EAC packages installed, but this boot did not use systemd-boot"
        return 0
    fi
    if [ "$BOOT_ESP" != /boot ]; then
        return 0
    fi

    EAC_ARCH_STATE=set-up
    add_finding ok "$area" state.set-up "EAC boot is set up (packages, keys, Secure Boot, systemd-boot)"
    if [ "$BOOT_ESP_READABLE" -eq 1 ]; then
        if [ ! -f "$(sysfile /boot/loader/entries/cachyos-eac.conf)" ]; then
            add_finding warn "$area" state.no-entry "Boot entry loader/entries/cachyos-eac.conf is missing" \
                "eac-arch play needs it. To recreate it, roll back phase 1 and run setup again."
        fi
    else
        add_finding root "$area" state.entry-unknown "EAC boot entry on the ESP not checked"
    fi
    kernel=$(cmd_output uname -r)
    case "$kernel" in
        *cachyos-eac*)
            add_finding info "$area" state.in-eac "Running the EAC kernel right now ($kernel)" \
                "Run eac-status for the full EAC verification." ;;
    esac
}
