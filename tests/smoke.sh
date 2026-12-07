#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Minimal smoke tests that need neither root nor bats. They will move to
# bats once the check suite exists.
set -euo pipefail

root=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
bin="$root/bin/eac-arch"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0

expect_rc() {
    # expect_rc <expected rc> <description> <cmd...>
    local want=$1 desc=$2 got=0
    shift 2
    "$@" >"$tmp/out" 2>&1 || got=$?
    if [ "$got" -eq "$want" ]; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s (rc %s, want %s)\n' "$desc" "$got" "$want"
        sed 's/^/  | /' "$tmp/out"
        fail=$((fail + 1))
    fi
}

expect_rc 0 "--help" "$bin" --help
expect_rc 0 "--version" "$bin" --version
expect_rc 2 "no command" "$bin"
expect_rc 2 "unknown command" "$bin" frobnicate
expect_rc 2 "unknown option" "$bin" --frob
expect_rc 0 "check --help" "$bin" check --help
expect_rc 2 "check unknown argument" "$bin" check --frob
expect_rc 0 "setup --help" "$bin" setup --help
expect_rc 2 "setup unknown argument" "$bin" setup --frob
expect_rc 1 "setup refuses without root" env EAC_ARCH_UID=1000 "$bin" setup
expect_rc 0 "update --help" "$bin" update --help
expect_rc 1 "update refuses without root" env EAC_ARCH_UID=1000 "$bin" update
expect_rc 0 "play --help" "$bin" play --help
expect_rc 2 "play unknown argument" "$bin" play --frob
expect_rc 0 "fix --help" "$bin" fix --help
expect_rc 2 "fix without action" "$bin" fix
expect_rc 2 "fix unknown name" env EAC_ARCH_UID=0 "$bin" fix apply nope
expect_rc 0 "status --help" "$bin" status --help
expect_rc 2 "status unknown argument" "$bin" status --frob
expect_rc 0 "rollback --help" "$bin" rollback --help
expect_rc 1 "rollback refuses without root" env EAC_ARCH_UID=1000 "$bin" rollback

# Injection seams in lib/common.sh
mkdir -p "$tmp/fx" "$tmp/root/proc"
printf 'BootCurrent: 0001\n' > "$tmp/fx/efibootmgr.out"
printf '1\n' > "$tmp/fx/mokutil_--sb-state.rc"
printf 'BOOT_IMAGE=/vmlinuz quiet\n' > "$tmp/root/proc/cmdline"

probe() {
    # shellcheck source=../lib/common.sh
    . "$root/lib/common.sh"
    "$@"
}
export -f probe
export root

expect_rc 0 "fixture replay" bash -c '
    EAC_ARCH_FIXTURES='"$tmp/fx"' probe cmd_output efibootmgr | grep -qx "BootCurrent: 0001"'
expect_rc 1 "fixture rc" bash -c '
    EAC_ARCH_FIXTURES='"$tmp/fx"' probe cmd_output mokutil --sb-state'
expect_rc 127 "missing fixture" bash -c '
    EAC_ARCH_FIXTURES='"$tmp/fx"' probe cmd_output bootctl status'
# The inner script is single-quoted on purpose: it runs in a child bash.
# shellcheck disable=SC2016
expect_rc 0 "sysroot" bash -c '
    EAC_ARCH_SYSROOT='"$tmp/root"' probe cat "$(EAC_ARCH_SYSROOT='"$tmp/root"' probe sysfile /proc/cmdline)" | grep -q quiet'
expect_rc 0 "dry-run run prints, does not execute" bash -c '
    EAC_ARCH_DRY_RUN=1 probe run touch '"$tmp/should-not-exist"'; test ! -e '"$tmp/should-not-exist"

# make install: the installed command finds its libraries and quirks, for
# both the default and a custom prefix.
for prefix in /usr /usr/local; do
    rm -rf "$tmp/inst"
    expect_rc 0 "make install PREFIX=$prefix" make -s -C "$root" install DESTDIR="$tmp/inst" PREFIX="$prefix"
    expect_rc 0 "installed --version ($prefix)" "$tmp/inst$prefix/bin/eac-arch" --version
    # shellcheck disable=SC2016
    expect_rc 0 "installed quirks found ($prefix)" bash -c '
        EAC_ARCH_LIB='"$tmp/inst$prefix/lib/eac-arch"'
        . "$EAC_ARCH_LIB/common.sh"; . "$EAC_ARCH_LIB/quirks.sh"
        test -f "$EAC_ARCH_SHARE/quirks/lenovo.conf"'
    expect_rc 0 "make uninstall PREFIX=$prefix" make -s -C "$root" uninstall DESTDIR="$tmp/inst" PREFIX="$prefix"
    expect_rc 0 "uninstall removes the command ($prefix)" test ! -e "$tmp/inst$prefix/bin/eac-arch"
done

printf 'smoke: %d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
    exit 1
fi
