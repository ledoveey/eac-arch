#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Scenario tests for `eac-arch check`. Each tests/scenarios/<name>.sh builds
# a synthetic machine; its porcelain output and exit code must match
# tests/scenarios/<name>.expected. No root, no network, no real system data.
#
#   tests/check.sh            run all scenarios
#   tests/check.sh --update   rewrite the .expected files (review the diff!)
#   tests/check.sh <name>     run one scenario, also print the human report
set -euo pipefail

root=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
update=0
only=""
for a in "$@"; do
    case "$a" in
        --update) update=1 ;;
        *) only=$a ;;
    esac
done

# shellcheck source=../lib/common.sh
. "$root/lib/common.sh"
# shellcheck source=lib/fixture.sh
. "$root/tests/lib/fixture.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0
fail=0

run_check() {
    # run_check <dir> <args...>: prints output, returns check's exit code.
    local dir=$1 uid
    shift
    uid=$(cat "$dir/uid")
    EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" EAC_ARCH_UID="$uid" \
        NO_COLOR=1 "$root/bin/eac-arch" check "$@"
}

for s in "$root"/tests/scenarios/*.sh; do
    name=$(basename "$s" .sh)
    if [ -n "$only" ]; then
        if [ "$only" != "$name" ]; then
            continue
        fi
    fi
    dir="$tmp/$name"
    (
        unset -f scenario
        # shellcheck source=/dev/null
        . "$s"
        fx_init "$dir"
        scenario
        printf '%s\n' "$FX_UID" > "$dir/uid"
    )
    rc=0
    run_check "$dir" --porcelain >"$dir/out" 2>"$dir/err" || rc=$?
    printf 'rc\t%s\n' "$rc" >> "$dir/out"
    expected="$root/tests/scenarios/$name.expected"

    problem=""
    if grep -q 'missing fixture' "$dir/err"; then
        problem="missing fixture(s)"
    elif [ -s "$dir/err" ]; then
        problem="unexpected stderr"
    fi
    hrc=0
    run_check "$dir" >"$dir/human" 2>&1 || hrc=$?
    if [ "$hrc" -ne "$rc" ]; then
        problem="human output exit code $hrc differs from porcelain $rc"
    fi

    if [ "$update" -eq 1 ]; then
        cp "$dir/out" "$expected"
    elif [ ! -f "$expected" ]; then
        problem="${problem:+$problem; }no $name.expected (run with --update)"
    elif ! diff -u "$expected" "$dir/out" > "$dir/diff"; then
        problem="${problem:+$problem; }output differs"
    fi

    if [ -n "$only" ]; then
        cat "$dir/human"
    fi
    if [ -z "$problem" ]; then
        pass=$((pass + 1))
        printf 'ok    %s\n' "$name"
    else
        fail=$((fail + 1))
        printf 'FAIL  %s: %s\n' "$name" "$problem"
        sed 's/^/      | /' "$dir/err"
        if [ -f "$dir/diff" ]; then
            sed 's/^/      | /' "$dir/diff"
        fi
    fi
done

printf 'check scenarios: %d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
    exit 1
fi
