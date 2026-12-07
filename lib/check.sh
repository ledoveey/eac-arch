# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch check`: read-only report and verdict. Changes nothing.

# shellcheck source=findings.sh
. "$EAC_ARCH_LIB/findings.sh"
# shellcheck source=efi.sh
. "$EAC_ARCH_LIB/efi.sh"
# shellcheck source=quirks.sh
. "$EAC_ARCH_LIB/quirks.sh"
# shellcheck source=pkgs.sh
. "$EAC_ARCH_LIB/pkgs.sh"
# shellcheck source=syncdb.sh
. "$EAC_ARCH_LIB/syncdb.sh"
# shellcheck source=detect/system.sh
. "$EAC_ARCH_LIB/detect/system.sh"
# shellcheck source=detect/firmware.sh
. "$EAC_ARCH_LIB/detect/firmware.sh"
# shellcheck source=detect/platform.sh
. "$EAC_ARCH_LIB/detect/platform.sh"
# shellcheck source=detect/gpu.sh
. "$EAC_ARCH_LIB/detect/gpu.sh"
# shellcheck source=detect/boot.sh
. "$EAC_ARCH_LIB/detect/boot.sh"
# shellcheck source=detect/crypto.sh
. "$EAC_ARCH_LIB/detect/crypto.sh"
# shellcheck source=detect/modules.sh
. "$EAC_ARCH_LIB/detect/modules.sh"
# shellcheck source=detect/packages.sh
. "$EAC_ARCH_LIB/detect/packages.sh"
# shellcheck source=detect/state.sh
. "$EAC_ARCH_LIB/detect/state.sh"
# shellcheck source=fixes.sh
. "$EAC_ARCH_LIB/fixes.sh"

CHECK_AREAS=(system firmware platform boot crypto gpu modules packages state)

check_usage() {
    cat <<'EOF'
Usage: eac-arch check [--offline] [--porcelain]

Read-only report: is this machine ready for Easy Anti-Cheat Linux v2?
Changes nothing. Works without root; some checks then show [ROOT].

  --offline     Do not download package databases (uses local copies, if any).
                Always on when run as root: nothing is downloaded with root
                privileges. Run without sudo for the current version pins.
  --porcelain   Machine-readable output: level<TAB>area<TAB>id, then the verdict

Exit codes: 0 ready or already set up, 10 ready with changes, 20 unsupported.
EOF
}

cmd_check() {
    local porcelain=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --offline) SYNCDB_OFFLINE=1 ;;
            --porcelain) porcelain=1 ;;
            -h|--help) check_usage; return 0 ;;
            *) err "check: unknown argument: $1"; check_usage >&2; return 2 ;;
        esac
        shift
    done

    # Never download or unpack anything from the network as root. The local
    # copies in /var/lib/pacman/sync were verified by pacman; a run without
    # sudo checks the current pins.
    if is_root; then
        if [ "$SYNCDB_OFFLINE" -eq 0 ]; then
            SYNCDB_OFFLINE=1
            SYNCDB_ROOT_OFFLINE=1
        fi
    fi

    trap syncdb_cleanup EXIT
    if [ "$porcelain" -eq 0 ]; then
        info "eac-arch check (read-only, changes nothing)"
        if [ "$SYNCDB_OFFLINE" -eq 0 ]; then
            if [ -z "$EAC_ARCH_FIXTURES" ]; then
                info "Downloading package databases (core, extra, cachyos) to a temporary directory; --offline skips this"
            fi
        fi
    fi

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

    if [ "$porcelain" -eq 1 ]; then
        render_porcelain
    else
        render_human "${CHECK_AREAS[@]}"
    fi
    return "$(verdict_rc)"
}
