#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Unit tests for pure helper functions. No root, no network.
set -euo pipefail

root=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
EAC_ARCH_LIB="$root/lib"
# shellcheck source=../lib/common.sh
. "$root/lib/common.sh"
# shellcheck source=../lib/findings.sh
. "$root/lib/findings.sh"
# shellcheck source=../lib/syncdb.sh
. "$root/lib/syncdb.sh"
# shellcheck source=../lib/quirks.sh
. "$root/lib/quirks.sh"
# shellcheck source=../lib/detect/gpu.sh
. "$root/lib/detect/gpu.sh"
# shellcheck source=../lib/detect/boot.sh
. "$root/lib/detect/boot.sh"

pass=0
fail=0

t() {
    # t <description> <cmd...>: expect success
    if "${@:2}"; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s\n' "$1"
        fail=$((fail + 1))
    fi
}

f() {
    # f <description> <cmd...>: expect failure
    if "${@:2}"; then
        printf 'FAIL (expected false): %s\n' "$1"
        fail=$((fail + 1))
    else
        pass=$((pass + 1))
    fi
}

eq() {
    # eq <description> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s: expected [%s], got [%s]\n' "$1" "$2" "$3"
        fail=$((fail + 1))
    fi
}

# pin_matches
t "pin without pkgrel matches any pkgrel" pin_matches 620.85.02 620.85.02-1
t "pin without pkgrel ignores epoch" pin_matches 620.85.02 1:620.85.02-3
f "pin without pkgrel, newer version" pin_matches 620.85.02 620.90.01-1
t "pin with pkgrel exact" pin_matches 262.2-1 262.2-1
f "pin with pkgrel, other pkgrel" pin_matches 262.2-1 262.2-2
f "pin with pkgrel, other version" pin_matches 262.2-1 262.3-1

# nvidia_generation
eq "RTX 3060 Ti (GA104)" turing+ "$(nvidia_generation 0x2489)"
eq "RTX 2080 (TU104)" turing+ "$(nvidia_generation 0x1e82)"
eq "GTX 1650 (TU117)" turing+ "$(nvidia_generation 0x1f82)"
eq "GTX 1080 (GP104)" maxwell-volta "$(nvidia_generation 0x1b80)"
eq "GTX 970 (GM204)" maxwell-volta "$(nvidia_generation 0x13c2)"
eq "GTX 780 (GK110)" old "$(nvidia_generation 0x1004)"

# config parsers (text only, never sourced)
cfg=$(mktemp)
trap 'rm -f "$cfg"' EXIT
printf '%s\n' '# HOOKS=(commented)' 'MODULES=(nvidia nvidia_drm)' 'FILES=()' \
    'HOOKS=(base udev  # inline comment' '  autodetect "kms"' '  block)' \
    'default_uki="/boot/EFI/Linux/x.efi"  # comment' '#default_image="/boot/old.img"' \
    'touch /should-never-run' > "$cfg"
eq "multi-line array with comments and quotes" "base udev autodetect kms block" "$(conf_array "$cfg" HOOKS)"
eq "empty array" "" "$(conf_array "$cfg" FILES)"
f "unassigned array" conf_array "$cfg" NOPE
eq "scalar with quotes and comment" "/boot/EFI/Linux/x.efi" "$(conf_scalar "$cfg" default_uki)"
f "commented-out scalar" conf_scalar "$cfg" default_image

# offline mode never touches the network: a fake curl records any call
shim=$(mktemp -d)
printf '#!/bin/sh\ntouch "%s/called"\nexit 1\n' "$shim" > "$shim/curl"
chmod 755 "$shim/curl"
sync_with_fake_curl() (
    # Runs in a subshell, so PATH and the syncdb state do not leak.
    PATH="$shim:$PATH"
    EAC_ARCH_FIXTURES=""
    SYNCDB_OFFLINE=$1
    syncdb_load cachyos
    syncdb_cleanup
)
sync_with_fake_curl 1
f "offline: curl not called" test -e "$shim/called"
sync_with_fake_curl 0
t "online: curl is called (shim sanity check)" test -e "$shim/called"
rm -rf "$shim"

# fixture names
eq "fixture name" "df_-l_-B1_--output=target,avail,size" "$(_fixture_name df -l -B1 --output=target,avail,size)"
eq "fixture name with path" "systemd-cryptenroll_-dev-nvme0n1p2" "$(_fixture_name systemd-cryptenroll /dev/nvme0n1p2)"

# quirks
t "ASUS board vendor" quirks_find "ASUSTeK COMPUTER INC."
eq "ASUS quirk file" asus.conf "$(basename "$QUIRK_FILE")"
eq "ASUS: no firmware-builtin" no "$(quirk_get enroll_firmware_builtin)"
t "Gigabyte" quirks_find "Gigabyte Technology Co., Ltd."
t "MSI" quirks_find "Micro-Star International Co., Ltd."
f "unknown vendor" quirks_find "Example Computers Inc."
f "empty vendor" quirks_find ""

# findings and verdict
FINDINGS=()
EAC_ARCH_STATE=""
add_finding ok a x "fine"
eq "verdict ready" ready "$(verdict)"
add_finding change a y "will change"
eq "verdict changes" changes "$(verdict)"
eq "rc changes" 10 "$(verdict_rc)"
EAC_ARCH_STATE=set-up
eq "verdict set-up wins over change" set-up "$(verdict)"
add_finding blocker a z "stop"
eq "verdict blocker wins" unsupported "$(verdict)"
eq "rc unsupported" 20 "$(verdict_rc)"
t "has_finding" has_finding y
f "has_finding missing" has_finding nope

printf 'unit: %d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
    exit 1
fi
