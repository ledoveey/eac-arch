# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Firmware / board vendor quirks, from share/quirks/*.conf.
#
# File format (parsed, never sourced): one key=value per line, '#' comments.
#   name=ASUS
#   match=asus                   extended regex, case-insensitive, matched
#                                against board_vendor and sys_vendor
#   enroll_firmware_builtin=no   sbctl enroll-keys without --firmware-builtin
#   setupmode_after_reset=yes    SetupMode variable updates only after a reset
#   note=...                     free text, may repeat
#   firmware=...                 a step for the firmware visit, may repeat

# share/: next to lib/ in a checkout, <prefix>/share/eac-arch next to
# <prefix>/lib/eac-arch when installed, or /usr/share/eac-arch.
if [ -z "${EAC_ARCH_SHARE:-}" ]; then
    for EAC_ARCH_SHARE in "$(dirname -- "$EAC_ARCH_LIB")/share" \
        "$(dirname -- "$(dirname -- "$EAC_ARCH_LIB")")/share/eac-arch" /usr/share/eac-arch; do
        if [ -d "$EAC_ARCH_SHARE/quirks" ]; then
            break
        fi
    done
fi

QUIRK_FILE=""

quirks_find() {
    # quirks_find <vendor string>...: sets QUIRK_FILE to the first match.
    local f match v
    QUIRK_FILE=""
    for f in "$EAC_ARCH_SHARE"/quirks/*.conf; do
        if [ ! -f "$f" ]; then
            continue
        fi
        match=$(quirk_get_from "$f" match)
        if [ -z "$match" ]; then
            continue
        fi
        for v in "$@"; do
            if [ -z "$v" ]; then
                continue
            fi
            if grep -qiE -- "$match" <<< "$v"; then
                QUIRK_FILE=$f
                return 0
            fi
        done
    done
    return 1
}

quirk_get_from() {
    # quirk_get_from <file> <key>: all values of <key>, one per line.
    sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1"
}

quirk_get() {
    # quirk_get <key>: values from the matched quirk file (empty if none).
    if [ -z "$QUIRK_FILE" ]; then
        return 0
    fi
    quirk_get_from "$QUIRK_FILE" "$1"
}
