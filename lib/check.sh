# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch check`: read-only report and verdict. Changes nothing.

for _f in findings efi quirks pkgs syncdb \
          detect/system detect/firmware detect/platform detect/gpu \
          detect/boot detect/crypto detect/modules detect/packages detect/state; do
    # shellcheck source=/dev/null
    . "$EAC_ARCH_LIB/$_f.sh"
done
unset _f

CHECK_AREAS=(system firmware platform boot crypto gpu modules packages state)

check_usage() {
    cat <<'EOF'
Usage: eac-arch check [--offline] [--porcelain]

Read-only report: is this machine ready for Easy Anti-Cheat Linux v2?
Changes nothing. Works without root; some checks then show [ROOT].

  --offline     Do not download package databases (uses local copies, if any)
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
