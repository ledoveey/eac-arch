# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch play`: reboot once into the CachyOS (EAC) boot entry. The next
# boot after that is your normal default entry again (systemd-boot's
# one-shot LoaderEntryOneShot, set through logind).
#
# Checks first: setup is complete, Secure Boot is enforced, and systemd-boot
# knows the entry. Works without root where polkit lets you reboot.
#
# Exit codes: 0 rebooting (or already in the EAC boot), 1 error, 2 usage,
# 4 declined, 6 not ready (see message).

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

PLAY_ENTRY=cachyos-eac.conf

play_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] play [-y|--yes]

Reboots once into the "CachyOS (EAC)" boot entry; the boot after that is your
normal kernel again. Checks first that setup is complete, Secure Boot is
enforced and the entry exists. Asks before rebooting unless --yes is given.

Exit codes: 0 rebooting, 4 declined, 6 not ready (see the message).
EOF
}

play_entry_known() {
    # systemd-boot entries as logind sees them (works without root, even
    # when the ESP itself is root-only).
    local out
    if ! out=$(cmd_output systemctl reboot --boot-loader-entry=help 2>/dev/null); then
        return 1
    fi
    grep -qxF -- "$PLAY_ENTRY" <<< "$out"
}

play_exec() {
    # play_exec <cmd...>: run, or print in a dry run, or log in tests.
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "$(_act_cmdline "$@")"
        return 0
    fi
    if [ -n "$EAC_ARCH_CMD_LOG" ]; then
        printf '%s\n' "$(_act_cmdline "$@")" >> "$EAC_ARCH_CMD_LOG"
        return 0
    fi
    if [ -n "$EAC_ARCH_SYSROOT" ]; then
        die "internal: refusing to run '$1' with a sysroot set and no command log"
    fi
    "$@"
}

cmd_play() {
    local yes=0 phase kernel answer=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            -y|--yes) yes=1 ;;
            -h|--help) play_usage; return 0 ;;
            *) err "play: unknown argument: $1"; play_usage >&2; return 2 ;;
        esac
        shift
    done

    kernel=$(cmd_output uname -r)
    case "$kernel" in
        *cachyos-eac*)
            ok "Already running the EAC kernel ($kernel). Have fun."
            return 0 ;;
    esac

    phase=$(state_get phase)
    if [ "$phase" != complete ]; then
        err "Setup is not complete (state: ${phase:-not started}); see eac-arch status."
        return 6
    fi
    detect_firmware
    if [ "${FW_SECURE_BOOT:-}" != 1 ] || [ "${FW_SETUP_MODE:-}" != 0 ]; then
        err "Secure Boot is not enforced right now; EAC would refuse to run. Enable it in the firmware."
        return 6
    fi
    if ! play_entry_known; then
        err "systemd-boot does not list $PLAY_ENTRY; see eac-arch check."
        return 6
    fi

    info "Rebooting once into \"CachyOS (EAC)\"; the next boot is your normal kernel again."
    if [ "$yes" -eq 0 ]; then
        if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
            printf 'Reboot now? Save your work first. [y/N]: '
            if read -r answer; then
                :
            fi
            case "$answer" in
                y|Y|yes|YES) ;;
                *) msg "Not rebooting."; return 4 ;;
            esac
        fi
    fi
    play_exec systemctl reboot "--boot-loader-entry=$PLAY_ENTRY"
}
