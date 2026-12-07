# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Read-only access to pacman sync databases, without root and without
# touching /var/lib/pacman. Used by `check` for version pins and for AUR
# packages that also exist in [cachyos].
#
# Sources, in order:
#   fixtures   $EAC_ARCH_FIXTURES/syncdb/<repo>/<pkg-ver>/desc (tests)
#   online     download <repo>.db from a mirror into a temporary directory
#   local      /var/lib/pacman/sync/<repo>.db (may be stale)
#
# The data is informational: check never installs anything. setup goes
# through pacman, which verifies the database signatures itself.

SYNCDB_TMP=""
SYNCDB_OFFLINE=0
SYNCDB_ROOT_OFFLINE=0   # offline forced because check runs as root
declare -A SYNCDB_DIR=()     # repo -> extracted directory
declare -A SYNCDB_SOURCE=()  # repo -> fixture | online | local

# Literal pacman mirrorlist variables, substituted in _syncdb_url.
# shellcheck disable=SC2016
CACHYOS_DEFAULT_SERVER='https://mirror.cachyos.org/repo/$arch/$repo'
# shellcheck disable=SC2016
ARCH_DEFAULT_SERVER='https://geo.mirror.pkgbuild.com/$repo/os/$arch'

syncdb_cleanup() {
    if [ -n "$SYNCDB_TMP" ]; then
        rm -rf -- "$SYNCDB_TMP"
    fi
}

_first_server() {
    # _first_server <mirrorlist path> <default>
    local line=""
    if line=$(sys_cat "$1" 2>/dev/null); then
        line=$(sed -n 's/^[[:space:]]*Server[[:space:]]*=[[:space:]]*//p' <<< "$line" | head -n1)
    fi
    if [ -z "$line" ]; then
        line=$2
    fi
    printf '%s' "$line"
}

_syncdb_url() {
    # _syncdb_url <repo>
    local server
    if [ "$1" = cachyos ]; then
        server=$(_first_server /etc/pacman.d/cachyos-mirrorlist "$CACHYOS_DEFAULT_SERVER")
    else
        server=$(_first_server /etc/pacman.d/mirrorlist "$ARCH_DEFAULT_SERVER")
    fi
    server=${server//\$repo/$1}
    server=${server//\$arch/x86_64}
    printf '%s/%s.db' "${server%/}" "$1"
}

_syncdb_extract() {
    # _syncdb_extract <repo> <db file>
    local dir="$SYNCDB_TMP/$1"
    # A fresh directory every time: extracting a newer database over an old
    # one would leave both package versions side by side.
    rm -rf -- "$dir"
    mkdir -p -- "$dir"
    if ! bsdtar --no-same-owner --no-same-permissions -xf "$2" -C "$dir" 2>/dev/null; then
        return 1
    fi
    SYNCDB_DIR[$1]=$dir
}

syncdb_load() {
    # syncdb_load <repo>...: makes each repo available, if possible.
    local repo file
    if [ -z "$SYNCDB_TMP" ]; then
        SYNCDB_TMP=$(mktemp -d "${TMPDIR:-/tmp}/eac-arch-syncdb.XXXXXX")
    fi
    for repo in "$@"; do
        if [ -n "$EAC_ARCH_FIXTURES" ]; then
            if [ -d "$EAC_ARCH_FIXTURES/syncdb/$repo" ]; then
                SYNCDB_DIR[$repo]="$EAC_ARCH_FIXTURES/syncdb/$repo"
                SYNCDB_SOURCE[$repo]=fixture
            fi
            continue
        fi
        if [ "$SYNCDB_OFFLINE" -eq 0 ]; then
            file="$SYNCDB_TMP/$repo.db"
            if curl -fsSL --proto =https --connect-timeout 10 --max-time 120 -o "$file" "$(_syncdb_url "$repo")" 2>/dev/null; then
                if _syncdb_extract "$repo" "$file"; then
                    SYNCDB_SOURCE[$repo]=online
                    continue
                fi
            fi
        fi
        file="/var/lib/pacman/sync/$repo.db"
        if [ -r "$file" ]; then
            if _syncdb_extract "$repo" "$file"; then
                SYNCDB_SOURCE[$repo]=local
            fi
        fi
    done
}

syncdb_has_repo() {
    [ -n "${SYNCDB_DIR[$1]:-}" ]
}

_syncdb_pkgdir() {
    # _syncdb_pkgdir <repo> <pkg>: directory of the package entry.
    local dir=${SYNCDB_DIR[$1]:-} d name
    if [ -z "$dir" ]; then
        return 1
    fi
    for d in "$dir/$2"-*/; do
        if [ ! -f "$d/desc" ]; then
            continue
        fi
        name=$(sed -n '/^%NAME%$/{n;p;q}' "$d/desc")
        if [ "$name" = "$2" ]; then
            printf '%s' "${d%/}"
            return 0
        fi
    done
    return 1
}

syncdb_field() {
    # syncdb_field <repo> <pkg> <FIELD>: values of %FIELD%, one per line.
    local d
    if ! d=$(_syncdb_pkgdir "$1" "$2"); then
        return 1
    fi
    awk -v f="%$3%" '$0 == f { on = 1; next } /^$/ { on = 0 } on { print }' "$d/desc"
}

syncdb_version() {
    # syncdb_version <repo> <pkg>
    local v
    if ! v=$(syncdb_field "$1" "$2" VERSION); then
        return 1
    fi
    if [ -z "$v" ]; then
        return 1
    fi
    printf '%s' "$v"
}

syncdb_pin() {
    # syncdb_pin <repo> <pkg> <dependency>: version in "<dependency>=<version>".
    local deps
    if ! deps=$(syncdb_field "$1" "$2" DEPENDS); then
        return 1
    fi
    sed -n "s/^$3=//p" <<< "$deps" | head -n1
}

syncdb_names() {
    # syncdb_names <repo>: all package names in the repo.
    local dir=${SYNCDB_DIR[$1]:-}
    if [ -z "$dir" ]; then
        return 1
    fi
    find "$dir" -mindepth 2 -maxdepth 2 -name desc -exec awk 'prev == "%NAME%" { print } { prev = $0 }' {} + | sort -u
}

pin_matches() {
    # pin_matches <pin> <version>: a pin without pkgrel ("620.85.02") matches
    # any pkgrel; a pin with pkgrel ("262.2-1") must match exactly. An epoch
    # in the repo version ("1:620.85.02-1") is ignored when the pin has none.
    local pin=$1 ver=$2
    case "$pin" in
        *:*) ;;
        *) ver=${ver#*:} ;;
    esac
    case "$pin" in
        *-*) [ "$pin" = "$ver" ] ;;
        *) [ "$pin" = "${ver%-*}" ] ;;
    esac
}
