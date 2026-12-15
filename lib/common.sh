# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Shared helpers for eac-arch: output, confirmation, dry-run and the
# injection seams that let tests replace system files and command output.
#
# This file is sourced, never executed. The caller sets `set -euo pipefail`.
#
# Style rules: one test per line, negation only via
# `if cmd; then ...; fi` (never `! cmd` or `a && b` chains under set -e),
# capture command output into a variable before grepping it.

# --- Output ---------------------------------------------------------------

EAC_ARCH_COLOR=0
if [ -t 1 ]; then
    if [ -z "${NO_COLOR:-}" ]; then
        EAC_ARCH_COLOR=1
    fi
fi

_c() {
    # _c <sgr> <text>: colourise when stdout is a terminal.
    if [ "$EAC_ARCH_COLOR" -eq 1 ]; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

msg()  { printf '%s\n' "$*"; }
info() { printf '%s %s\n' "$(_c '1;34' '::')" "$*"; }
ok()   { printf '%s %s\n' "$(_c '1;32' '[ OK ]')" "$*"; }
warn() { printf '%s %s\n' "$(_c '1;33' '[WARN]')" "$*" >&2; }
err()  { printf '%s %s\n' "$(_c '1;31' '[FAIL]')" "$*" >&2; }

die() {
    # die <message> [exit code]
    err "$1"
    exit "${2:-1}"
}

# --- Dry run --------------------------------------------------------------

# Every mutating step goes through `run`. With EAC_ARCH_DRY_RUN=1 it only
# prints the command, so `--dry-run` shows the full plan without touching
# the system.
EAC_ARCH_DRY_RUN="${EAC_ARCH_DRY_RUN:-0}"

run() {
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        printf '%s %s\n' "$(_c '1;36' '[dry-run]')" "$(printf '%q ' "$@")"
        return 0
    fi
    "$@"
}

# --- Confirmation ---------------------------------------------------------

confirm() {
    # confirm <prompt> <word>: the user must type <word> exactly.
    # Used for every destructive or boot-affecting step. In dry-run mode the
    # prompt is printed and treated as declined, so nothing proceeds silently.
    local prompt=$1 word=$2 answer=""
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        msg "$prompt [type '$word' to continue] (dry-run: not asking)"
        return 1
    fi
    printf '%s [type %s to continue]: ' "$prompt" "'$word'"
    if read -r answer; then
        :
    fi
    if [ "$answer" = "$word" ]; then
        return 0
    fi
    return 1
}

is_interactive() {
    # True when a person can answer: stdin is a terminal. Tests set
    # EAC_ARCH_INTERACTIVE=1 or 0 instead.
    case "${EAC_ARCH_INTERACTIVE:-}" in
        1) return 0 ;;
        0) return 1 ;;
    esac
    [ -t 0 ]
}

# --- Injection seams for tests -------------------------------------------

# EAC_ARCH_SYSROOT: prefix for reading system files (/sys, /proc, /etc, the
# ESP). Tests point it at a fixture tree. Empty on a real system.
EAC_ARCH_SYSROOT="${EAC_ARCH_SYSROOT:-}"

sysfile() {
    # sysfile </absolute/path>: path to read, honouring EAC_ARCH_SYSROOT.
    printf '%s%s' "$EAC_ARCH_SYSROOT" "$1"
}

# EAC_ARCH_FIXTURES: directory with captured command output. When set,
# `cmd_output efibootmgr -v` prints $EAC_ARCH_FIXTURES/efibootmgr_-v.out
# (and fails with the code in a matching .rc file, if any) instead of
# running the command. Empty on a real system.
EAC_ARCH_FIXTURES="${EAC_ARCH_FIXTURES:-}"

_fixture_name() {
    local IFS=_
    local name="$*"
    name=${name//\//-}
    name=${name// /_}
    printf '%s' "$name"
}

cmd_output() {
    # cmd_output <cmd> [args...]: run a read-only command or replay a fixture.
    local base rc
    if [ -z "$EAC_ARCH_FIXTURES" ]; then
        "$@"
        return
    fi
    base="$EAC_ARCH_FIXTURES/$(_fixture_name "$@")"
    if [ ! -e "$base.out" ]; then
        if [ ! -e "$base.rc" ]; then
            err "missing fixture: $base.out"
            return 127
        fi
    fi
    if [ -e "$base.out" ]; then
        cat "$base.out"
    fi
    rc=0
    if [ -e "$base.rc" ]; then
        rc=$(cat "$base.rc")
    fi
    return "$rc"
}

have_cmd() {
    # have_cmd <name>: true if the command exists (or a fixture marks it so).
    if [ -n "$EAC_ARCH_FIXTURES" ]; then
        if [ -e "$EAC_ARCH_FIXTURES/missing-commands" ]; then
            if grep -qxF "$1" "$EAC_ARCH_FIXTURES/missing-commands"; then
                return 1
            fi
        fi
        return 0
    fi
    command -v "$1" >/dev/null 2>&1
}

# --- Privilege and readability -------------------------------------------

# EAC_ARCH_UID: override the effective uid (tests simulate root / non-root).
is_root() {
    local uid="${EAC_ARCH_UID:-}"
    if [ -z "$uid" ]; then
        uid=$(id -u)
    fi
    [ "$uid" -eq 0 ]
}

sys_readable() {
    # sys_readable </absolute/path>: readable, honouring the sysroot and the
    # fixture list $EAC_ARCH_FIXTURES/unreadable (one path prefix per line),
    # which simulates root-only paths such as an ESP mounted with umask 0077.
    local p=$1 prefix
    if [ -n "$EAC_ARCH_FIXTURES" ]; then
        if [ -e "$EAC_ARCH_FIXTURES/unreadable" ]; then
            if ! is_root; then
                while IFS= read -r prefix; do
                    if [ -z "$prefix" ]; then
                        continue
                    fi
                    case "$p" in
                        "$prefix"|"$prefix"/*) return 1 ;;
                    esac
                done < "$EAC_ARCH_FIXTURES/unreadable"
            fi
        fi
    fi
    [ -r "$(sysfile "$p")" ]
}

sys_cat() {
    # sys_cat </absolute/path>: print a system file, or nothing (rc 1).
    local f
    f=$(sysfile "$1")
    if ! sys_readable "$1"; then
        return 1
    fi
    if [ ! -f "$f" ]; then
        return 1
    fi
    cat -- "$f"
}

sys_first_line() {
    # sys_first_line </absolute/path>: first line, trailing spaces removed.
    local line=""
    if ! line=$(sys_cat "$1"); then
        return 1
    fi
    line=${line%%$'\n'*}
    printf '%s' "${line%"${line##*[![:space:]]}"}"
}
