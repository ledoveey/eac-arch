# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch update`: updates Arch and the EAC packages in one pacman
# transaction, through the eac-arch pacman config (/etc/eac-arch/pacman.conf).
#
# The EAC packages pin exact versions: linux-cachyos-eac-nvidia-open needs
# one nvidia-utils, systemd-boot-cachyos-signed one systemd. When Arch is
# ahead of CachyOS, the only safe action is to wait, so the pins are checked
# BEFORE anything changes:
#   - the databases are synced into a private database path
#     ($EAC_ARCH_STATE_DIR/checkdb, with the real local database linked in,
#     like checkupdates does), so /var/lib/pacman/sync stays as it is and a
#     declined or refused update never leaves a half-synced system behind;
#   - pacman itself reads the versions (-Si); nothing downloaded is unpacked
#     by eac-arch.
# Only when every pin matches does `pacman -Syu` run, once. It never forces
# (no -dd, no --overwrite); if the repositories change in between, pacman
# refuses the transaction on its own.
#
# Exit codes: 0 updated, 1 error, 2 usage, 5 verification failed after the
# update, 21 waiting for CachyOS (pins do not match; nothing changed).

# shellcheck source=setup.sh
. "$EAC_ARCH_LIB/setup.sh"

UPDATE_CHECKDB=""

update_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] update

Updates Arch and the EAC packages in one pacman transaction. First checks,
without touching the system's package databases, that the EAC packages fit
the current Arch versions; if CachyOS has not rebuilt them yet, it says so
and changes nothing. Needs root.

Exit codes: 0 updated, 5 verification failed after the update,
21 waiting for CachyOS (nothing changed).
EOF
}

_update_pacman() {
    # _update_pacman <args...>: read-only pacman call on the private databases.
    cmd_output pacman --config "$EAC_PACMAN_CONF" --dbpath "$UPDATE_CHECKDB" "$@"
}

update_field() {
    # update_field <repo/pkg> <Field>: a field of `pacman -Si`, or nothing.
    local out
    if ! out=$(_update_pacman -Si "$1" 2>/dev/null); then
        return 1
    fi
    sed -n "s/^$2[[:space:]]*:[[:space:]]*//p" <<< "$out" | head -n1
}

update_pin() {
    # update_pin <repo/pkg> <dependency>: version in "<dependency>=<version>".
    local deps tok
    if ! deps=$(update_field "$1" "Depends On"); then
        return 1
    fi
    for tok in $deps; do
        case "$tok" in
            "$2="*) printf '%s' "${tok#"$2="}"; return 0 ;;
        esac
    done
    return 1
}

update_check_pin() {
    # update_check_pin <repo/eac pkg> <dependency> <repo>: rc 1 on mismatch.
    local pin have
    pin=$(update_pin "$1" "$2" || true)
    have=$(update_field "$3/$2" Version || true)
    if [ -z "$pin" ]; then
        warn "No $2 pin found for $1"
        return 0
    fi
    if [ -z "$have" ]; then
        err "$2 not found in [$3]"
        return 1
    fi
    if pin_matches "$pin" "$have"; then
        ok "${1#*/} needs $2=$pin, [$3] has $have"
        return 0
    fi
    err "${1#*/} needs $2=$pin, but [$3] has $have"
    return 1
}

update_pins_ok() {
    local bad=0 dir
    UPDATE_CHECKDB="$EAC_ARCH_STATE_DIR/checkdb"
    dir=$(sysfile "$UPDATE_CHECKDB")
    mkdir -p -- "$dir"
    ln -sfn -- /var/lib/pacman/local "$dir/local"
    info "Checking the version pins against fresh databases (private copy in $UPDATE_CHECKDB)"
    if ! _update_pacman -Sy >/dev/null 2>&1; then
        err "pacman could not sync the databases (network?)"
        return 1
    fi
    if ! update_check_pin cachyos/systemd-boot-cachyos-signed systemd core; then
        bad=1
    fi
    if pkg_installed linux-cachyos-eac-nvidia-open; then
        if ! update_check_pin cachyos/linux-cachyos-eac-nvidia-open nvidia-utils extra; then
            bad=1
        fi
    fi
    return "$bad"
}

cmd_update() {
    local conf foreign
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
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Dry run: checks the pins, shows the changes, changes nothing"
    fi

    # The config follows /etc/pacman.conf and the current AUR packages.
    act_begin update
    conf=$(sys_cat /etc/pacman.conf)
    foreign=$(cmd_output pacman -Qqm 2>/dev/null | tr '\n' ' ' || true)
    pacman_eac_conf "$conf" "$foreign" | act_write "$EAC_PACMAN_CONF" 644

    if ! update_pins_ok; then
        err "CachyOS has not rebuilt the EAC packages for the current Arch versions yet."
        msg "Wait (usually a few days) and run update again. Nothing was updated, and the"
        msg "system's package databases were not touched. Never force it (-dd, --overwrite)."
        return 21
    fi

    info "Updating Arch and the EAC packages in one transaction"
    act_run - pacman --config "$EAC_PACMAN_CONF" -Syu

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
