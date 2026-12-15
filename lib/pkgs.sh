# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installed packages (pacman -Q), loaded once.

declare -A PKG_VERSION=()
PKGS_LOADED=0

pkgs_load() {
    local out name ver
    if [ "$PKGS_LOADED" -eq 1 ]; then
        return 0
    fi
    PKGS_LOADED=1
    if ! have_cmd pacman; then
        return 1
    fi
    if ! out=$(cmd_output pacman -Q 2>/dev/null); then
        return 1
    fi
    while read -r name ver; do
        if [ -n "$name" ]; then
            PKG_VERSION[$name]=$ver
        fi
    done <<< "$out"
}

pkg_installed() {
    [ -n "${PKG_VERSION[$1]:-}" ]
}

pkg_version() {
    printf '%s' "${PKG_VERSION[$1]:-}"
}

pkg_kernels() {
    # Installed Arch kernel packages (linux, linux-lts, linux-zen, ...),
    # excluding headers, docs, firmware and the EAC kernel.
    local name
    for name in "${!PKG_VERSION[@]}"; do
        case "$name" in
            linux|linux-lts|linux-zen|linux-hardened|linux-rt|linux-rt-lts) printf '%s\n' "$name" ;;
        esac
    done | sort
}

pacman_repo_enabled() {
    # pacman_repo_enabled <repo>: /etc/pacman.conf has a [<repo>] section.
    # An unreadable pacman.conf counts as enabled (unknown, no blocker).
    local conf
    if ! conf=$(sys_cat /etc/pacman.conf); then
        return 0
    fi
    grep -q "^[[:space:]]*\[$1\][[:space:]]*\(#.*\)\{0,1\}$" <<< "$conf"
}

pkg_qi_field() {
    # pkg_qi_field <pkg> <Field>: a field of `pacman -Qi`, or rc 1.
    local out
    if ! out=$(cmd_output pacman -Qi "$1" 2>/dev/null); then
        return 1
    fi
    sed -n "s/^$2[[:space:]]*:[[:space:]]*//p" <<< "$out" | head -n1
}

pkg_local_build() {
    # pkg_local_build <pkg>: the installed package is a local makepkg build
    # (AUR): "Validated By : None". Unknown (no pacman -Qi): no.
    local validated
    validated=$(pkg_qi_field "$1" "Validated By" || true)
    case " $validated " in
        *" None "*) return 0 ;;
    esac
    return 1
}

pkg_repo_signed_by() {
    # pkg_repo_signed_by <pkg> <packager>: the installed package was
    # installed from a repository with a verified signature ("Validated By"
    # names Signature) and was built by <packager>. A local makepkg build
    # (AUR) shows "Validated By : None" and the builder's PACKAGER.
    local validated packager
    if [ -z "$2" ]; then
        return 1
    fi
    validated=$(pkg_qi_field "$1" "Validated By" || true)
    case " $validated " in
        *" Signature "*) ;;
        *) return 1 ;;
    esac
    packager=$(pkg_qi_field "$1" Packager || true)
    [ "$packager" = "$2" ]
}

# --- Packages installed from [cachyos] ---------------------------------------
#
# setup and update record the packages their transaction installed from
# [cachyos] besides the EAC packages (for example nvidia-580xx-utils and its
# dependencies, which the EAC 580xx module pulls in when they are not
# installed): $EAC_CACHYOS_RECORD, one package name per line, root only.
# They are foreign to /etc/pacman.conf like AUR packages, but update must
# upgrade them from [cachyos] together with the EAC packages (their version
# pins), and rollback removes them with the EAC packages.

EAC_CACHYOS_RECORD="${EAC_ARCH_STATE_DIR:-/var/lib/eac-arch}/cachyos-packages"
CACHYOS_RECORDED=""        # recorded packages, space separated
CACHYOS_RECORD_PRESENT=0   # 1 when the record exists and is readable

cachyos_record_load() {
    # Reads the record. Missing or unreadable (check without root): empty.
    local text p
    CACHYOS_RECORDED=""
    CACHYOS_RECORD_PRESENT=0
    if ! text=$(sys_cat "$EAC_CACHYOS_RECORD" 2>/dev/null); then
        return 0
    fi
    CACHYOS_RECORD_PRESENT=1
    while read -r p; do
        p=${p%%#*}
        p=${p%"${p##*[![:space:]]}"}
        case "$p" in
            ""|*[!a-zA-Z0-9@._+-]*) continue ;;
        esac
        CACHYOS_RECORDED="$CACHYOS_RECORDED $p"
    done <<< "$text"
    CACHYOS_RECORDED=${CACHYOS_RECORDED# }
}

cachyos_record_drop_local() {
    # Recorded packages that are local builds now (reinstalled from the AUR
    # since) no longer count as from [cachyos]: dropped from
    # CACHYOS_RECORDED (not from the file), so they are ignored by the
    # eac-arch config again and never replaced or removed.
    local p keep=""
    for p in $CACHYOS_RECORDED; do
        if pkg_installed "$p"; then
            if pkg_local_build "$p"; then
                warn "$p is recorded as installed from [cachyos], but the installed build is a local (AUR) build; it is treated as an AUR package"
                continue
            fi
        fi
        keep="$keep $p"
    done
    CACHYOS_RECORDED=${keep# }
}

cachyos_recorded() {
    # cachyos_recorded <pkg>: the package is in the loaded record.
    case " $CACHYOS_RECORDED " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}
