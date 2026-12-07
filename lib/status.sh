# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch status`: where setup stands and what to do next. Read-only,
# works without root (the backups themselves are root only).

# shellcheck source=findings.sh
. "$EAC_ARCH_LIB/findings.sh"
# shellcheck source=efi.sh
. "$EAC_ARCH_LIB/efi.sh"
# shellcheck source=quirks.sh
. "$EAC_ARCH_LIB/quirks.sh"
# shellcheck source=detect/firmware.sh
. "$EAC_ARCH_LIB/detect/firmware.sh"
# shellcheck source=actions.sh
. "$EAC_ARCH_LIB/actions.sh"

status_usage() {
    cat <<'EOF'
Usage: eac-arch status [--porcelain]

Shows where setup stands and the next step. Read-only.

  --porcelain   key<TAB>value lines: phase, next, secure-boot, journal
EOF
}

status_next() {
    # status_next <phase>: the next step, one line.
    case "$1" in
        '') printf 'not started: run eac-arch check, then sudo eac-arch setup' ;;
        1-running) printf 'phase 1 stopped before the end: run sudo eac-arch setup again (it continues), or sudo eac-arch rollback' ;;
        1-done) printf 'firmware visit (steps in %s/firmware-steps.txt), then sudo eac-arch setup' "$EAC_ARCH_STATE_DIR" ;;
        2-running) printf 'phase 2 stopped before the end: run sudo eac-arch setup again, or sudo eac-arch rollback' ;;
        2-done) printf 'reboot into your normal kernel with Secure Boot enabled, then sudo eac-arch setup' ;;
        complete) printf 'done: sudo eac-arch update to update; boot the EAC entry with systemctl reboot --boot-loader-entry=cachyos-eac.conf' ;;
        *) printf 'unknown state; see %s/state' "$EAC_ARCH_STATE_DIR" ;;
    esac
}

status_phase_name() {
    case "$1" in
        '') printf 'not started' ;;
        1-running) printf 'phase 1 incomplete' ;;
        1-done) printf 'phase 1 done' ;;
        2-running) printf 'phase 2 incomplete' ;;
        2-done) printf 'phase 2 done' ;;
        complete) printf 'complete' ;;
        *) printf '%s' "$1" ;;
    esac
}

cmd_status() {
    local porcelain=0 phase sb j changes=0 last="" line
    while [ $# -gt 0 ]; do
        case "$1" in
            --porcelain) porcelain=1 ;;
            -h|--help) status_usage; return 0 ;;
            *) err "status: unknown argument: $1"; status_usage >&2; return 2 ;;
        esac
        shift
    done

    phase=$(state_get phase)
    detect_firmware
    if [ "$FW_UEFI" -ne 1 ]; then
        sb=bios
    elif [ "$FW_SECURE_BOOT" = 1 ]; then
        if [ "$FW_SETUP_MODE" = 0 ]; then
            sb=enforced
        else
            sb=setup-mode
        fi
    elif [ "$FW_SETUP_MODE" = 1 ]; then
        sb=setup-mode
    elif [ -n "$FW_SECURE_BOOT" ]; then
        sb=off
    else
        sb=unknown
    fi
    j=$(sysfile "$EAC_ARCH_STATE_DIR/journal")
    if [ -r "$j" ]; then
        while IFS= read -r line; do
            case "$line" in
                *$'\t'note$'\t'*) ;;
                *) changes=$((changes + 1)) ;;
            esac
            last=${line%%$'\t'*}
        done < "$j"
    fi

    if [ "$porcelain" -eq 1 ]; then
        printf 'phase\t%s\n' "${phase:-none}"
        printf 'next\t%s\n' "$(status_next "$phase")"
        printf 'secure-boot\t%s\n' "$sb"
        printf 'journal\t%s\n' "$changes"
        return 0
    fi
    printf 'Setup:        %s\n' "$(status_phase_name "$phase")"
    printf 'Next:         %s\n' "$(status_next "$phase")"
    printf 'Secure Boot:  %s\n' "$sb"
    if [ "$FW_EAC_CA_IN_DB" -eq 1 ]; then
        printf 'EAC CA in db: yes\n'
    elif [ "$FW_UEFI" -eq 1 ]; then
        printf 'EAC CA in db: no\n'
    fi
    if [ -r "$j" ]; then
        printf 'Journal:      %s entries, last at %s (%s)\n' "$changes" "${last:-never}" "$EAC_ARCH_STATE_DIR/journal"
    else
        printf 'Journal:      none\n'
    fi
}
