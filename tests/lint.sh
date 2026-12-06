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

if command -v shellcheck >/dev/null 2>&1; then
    if ! shellcheck -x "${files[@]}"; then
        fail=1
    fi
    printf 'shellcheck: done\n'
else
    printf 'shellcheck: not installed, skipped\n'
fi

exit "$fail"
