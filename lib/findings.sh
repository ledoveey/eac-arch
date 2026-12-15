# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Collection of check findings and the final verdict.
#
# A finding is: level, area, id, message, hint (hint may be empty).
# Levels, from harmless to fatal:
#   ok       requirement met
#   info     worth knowing, no action
#   root     could not be verified without root
#   warn     works, but needs attention (e.g. a DKMS module missing in the EAC boot)
#   change   setup will change this (or asks you to change it in the firmware)
#   consent  setup (and update) stop before changing anything unless you agree
#            (asked in a terminal, or --accept-kernels-without-nvidia)
#   blocker  setup refuses to run on this machine
#
# Exit codes of `check`: 0 ready (or already set up), 10 ready with changes,
# 20 unsupported, 1 internal error, 2 usage error.

FINDINGS=()
EAC_ARCH_STATE=""   # "set-up" once the state detector sees a finished migration

add_finding() {
    # add_finding <level> <area> <id> <message> [hint]
    local level=$1 area=$2 id=$3 message=$4 hint=${5:-}
    case "$level" in
        ok|info|root|warn|change|consent|blocker) ;;
        *) die "internal: bad finding level '$level' ($id)" ;;
    esac
    message=${message//$'\t'/ }
    hint=${hint//$'\t'/ }
    FINDINGS+=("$level"$'\t'"$area"$'\t'"$id"$'\t'"$message"$'\t'"$hint")
}

count_level() {
    # count_level <level>: number of findings with that level.
    local f n=0
    for f in "${FINDINGS[@]}"; do
        if [ "${f%%$'\t'*}" = "$1" ]; then
            n=$((n + 1))
        fi
    done
    printf '%s' "$n"
}

has_finding() {
    # has_finding <id>
    local f rest
    for f in "${FINDINGS[@]}"; do
        rest=${f#*$'\t'}
        rest=${rest#*$'\t'}
        if [ "${rest%%$'\t'*}" = "$1" ]; then
            return 0
        fi
    done
    return 1
}

verdict() {
    # Prints the verdict name: unsupported | set-up | changes | ready
    if [ "$(count_level blocker)" -gt 0 ]; then
        printf 'unsupported'
    elif [ "$EAC_ARCH_STATE" = set-up ]; then
        printf 'set-up'
    elif [ "$(count_level change)" -gt 0 ]; then
        printf 'changes'
    else
        printf 'ready'
    fi
}

verdict_rc() {
    case "$(verdict)" in
        unsupported) printf '20' ;;
        changes) printf '10' ;;
        *) printf '0' ;;
    esac
}

_level_tag() {
    case "$1" in
        ok) _c '1;32' '[ OK ]' ;;
        info) _c '1;34' '[INFO]' ;;
        root) _c '1;35' '[ROOT]' ;;
        warn) _c '1;33' '[WARN]' ;;
        change) _c '1;36' '[CHNG]' ;;
        consent) _c '1;31' '[ASK!]' ;;
        blocker) _c '1;31' '[STOP]' ;;
    esac
}

render_porcelain() {
    # Stable, machine-readable output: level<TAB>area<TAB>id, then the verdict.
    local f level area id rest
    for f in "${FINDINGS[@]}"; do
        level=${f%%$'\t'*}; rest=${f#*$'\t'}
        area=${rest%%$'\t'*}; rest=${rest#*$'\t'}
        id=${rest%%$'\t'*}
        printf '%s\t%s\t%s\n' "$level" "$area" "$id"
    done
    printf 'verdict\t%s\n' "$(verdict)"
}

render_human() {
    # render_human <area>...: findings grouped by area in the given order.
    local area f level a id message hint rest shown
    for area in "$@"; do
        shown=0
        for f in "${FINDINGS[@]}"; do
            level=${f%%$'\t'*}; rest=${f#*$'\t'}
            a=${rest%%$'\t'*}; rest=${rest#*$'\t'}
            id=${rest%%$'\t'*}; rest=${rest#*$'\t'}
            message=${rest%%$'\t'*}; hint=${rest#*$'\t'}
            if [ "$a" != "$area" ]; then
                continue
            fi
            if [ "$shown" -eq 0 ]; then
                printf '\n%s\n' "$(_c 1 "$area")"
                shown=1
            fi
            printf '  %s %s\n' "$(_level_tag "$level")" "$message"
            if [ -n "$hint" ]; then
                printf '         -> %s\n' "$hint"
            fi
        done
    done

    printf '\n'
    case "$(verdict)" in
        unsupported)
            printf '%s %s\n' "$(_c '1;31' 'Verdict: unsupported.')" \
                "setup will refuse to run; see [STOP] above." ;;
        set-up)
            printf '%s %s\n' "$(_c '1;32' 'Verdict: already set up.')" \
                "The EAC boot is installed; check [WARN] items, if any." ;;
        changes)
            printf '%s %s\n' "$(_c '1;36' 'Verdict: ready with changes.')" \
                "setup will make the [CHNG] changes listed above." ;;
        ready)
            printf '%s\n' "$(_c '1;32' 'Verdict: ready.')" ;;
    esac
    if [ "$(count_level consent)" -gt 0 ]; then
        printf '%s\n' "setup stops for your consent before changing anything; see [ASK!] above."
    fi
    if [ "$(count_level root)" -gt 0 ]; then
        printf '%s\n' "Some checks need root ([ROOT]). For a complete report: sudo eac-arch check"
    fi
}
