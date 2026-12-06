# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installed packages (pacman -Q), loaded once.

declare -A PKG_VERSION=()
PKGS_LOADED=0

pkgs_load() {
    local out name ver
    if [ "$PKGS_LOADED" -eq 1 ]; then
        return 0
    fi
    PKGS_LOADED=1
    if ! have_cmd pacman; then
        return 1
    fi
    if ! out=$(cmd_output pacman -Q 2>/dev/null); then
        return 1
    fi
    while read -r name ver; do
        if [ -n "$name" ]; then
            PKG_VERSION[$name]=$ver
        fi
    done <<< "$out"
}

pkg_installed() {
    [ -n "${PKG_VERSION[$1]:-}" ]
}

pkg_version() {
    printf '%s' "${PKG_VERSION[$1]:-}"
}

pkg_kernels() {
    # Installed Arch kernel packages (linux, linux-lts, linux-zen, ...),
    # excluding headers, docs, firmware and the EAC kernel.
    local name
    for name in "${!PKG_VERSION[@]}"; do
        case "$name" in
            linux|linux-lts|linux-zen|linux-hardened|linux-rt|linux-rt-lts) printf '%s\n' "$name" ;;
        esac
    done | sort
}
