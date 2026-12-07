#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Static checks for all shell sources: bash -n always, shellcheck if
# installed, plus the project style rules that set -e
# does not enforce on its own.
set -euo pipefail

root=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
cd "$root"

files=()
while IFS= read -r -d '' f; do
    files+=("$f")
done < <(find bin lib tests -type f \( -name '*.sh' -o -path 'bin/*' \) -print0 | sort -z)

fail=0

for f in "${files[@]}"; do
    if ! bash -n "$f"; then
        printf 'bash -n failed: %s\n' "$f"
        fail=1
    fi
done
printf 'bash -n: %d files\n' "${#files[@]}"

# Style: no `! cmd` at statement start (set -e ignores it). `if ! cmd` is fine.
style=$(grep -nE '^[[:space:]]*! ' "${files[@]}" || true)
if [ -n "$style" ]; then
    printf 'style: bare negation (use if ...; then fail; fi):\n%s\n' "$style"
    fail=1
fi

# Two passes of the linter (config in .shellcheckrc):
#  1. entry points (bin/*, tests/*.sh) with -x, so the libraries they source
#     are followed and globals shared between files count as used;
#  2. every library on its own, with SC2034 (unused variable) excluded,
#     because shellcheck reports problems only in the files it was given and
#     a library's globals are used by other files.
if command -v shellcheck >/dev/null 2>&1; then
    entry=()
    libs=()
    for f in "${files[@]}"; do
        case "$f" in
            tests/*/*) libs+=("$f") ;;
            bin/*|tests/*.sh) entry+=("$f") ;;
            *) libs+=("$f") ;;
        esac
    done
    if ! shellcheck -x "${entry[@]}"; then
        fail=1
    fi
    if ! shellcheck -x -e SC2034 "${libs[@]}"; then
        fail=1
    fi
    printf 'shellcheck: %d entry points, %d libraries\n' "${#entry[@]}" "${#libs[@]}"
else
    printf 'shellcheck: not installed, skipped\n'
fi

exit "$fail"
