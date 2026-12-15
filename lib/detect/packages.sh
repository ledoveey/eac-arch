# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: pacman configuration, version pins of the EAC packages, AUR
# packages that also exist in [cachyos], free space on the root fs.
#
# linux-cachyos-eac-nvidia-open pins an exact nvidia-utils version,
# linux-cachyos-eac-nvidia-580xx an exact nvidia-580xx-utils version and
# systemd-boot-cachyos-signed an exact systemd version. When Arch is ahead of
# CachyOS, the only safe action is to wait.

EAC_PACKAGES="linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx linux-cachyos-eac-zfs linux-cachyos-eac-r8125 linux-cachyos-eac-headers systemd-boot-cachyos-signed cachyos-eac-signing-key cachyos-keyring cachyos-mirrorlist"

_check_zfs_module() {
    # ZFS in use: the signed EAC ZFS module must exist in [cachyos], and if
    # it pins zfs-utils, the installed zfs-utils must match the pin.
    local ver pin inst
    if [ "${ZFS_IN_USE:-0}" -ne 1 ]; then
        return 0
    fi
    if ! syncdb_has_repo cachyos; then
        add_finding info packages zfs.module-unknown "Could not look up $ZFS_EAC_MODULE ([cachyos] database not available)" \
            "setup checks it against fresh databases and stops before installing anything if it is missing."
        return 0
    fi
    if ! ver=$(syncdb_version cachyos "$ZFS_EAC_MODULE"); then
        add_finding blocker packages zfs.module-missing "ZFS is in use, but [cachyos] has no $ZFS_EAC_MODULE" \
            "Without the signed ZFS module the EAC kernel cannot import your pools (or mount a ZFS root). setup refuses."
        return 0
    fi
    add_finding ok packages zfs.module "$ZFS_EAC_MODULE $ver is in [cachyos]"
    pin=$(syncdb_pin cachyos "$ZFS_EAC_MODULE" zfs-utils || true)
    inst=$(pkg_version zfs-utils)
    if [ -z "$pin" ]; then
        return 0
    fi
    if [ -z "$inst" ]; then
        return 0
    fi
    if pin_matches "$pin" "$inst"; then
        add_finding ok packages pin.zfs-utils.ok "$ZFS_EAC_MODULE needs zfs-utils=$pin, installed $inst"
    else
        add_finding blocker packages pin.zfs-utils.mismatch "$ZFS_EAC_MODULE needs zfs-utils=$pin, but $inst is installed" \
            "pacman cannot install both. Wait until the versions match (archzfs/AUR and CachyOS rebuild at different times). Never force."
    fi
}

_check_r8125_module() {
    # r8125 in use: the signed EAC r8125 module must exist in [cachyos].
    local ver
    if [ "${R8125_IN_USE:-0}" -ne 1 ]; then
        return 0
    fi
    if ! syncdb_has_repo cachyos; then
        add_finding info packages r8125.module-unknown "Could not look up $R8125_EAC_MODULE ([cachyos] database not available)" \
            "setup checks it against fresh databases and stops before installing anything if it is missing."
        return 0
    fi
    if ! ver=$(syncdb_version cachyos "$R8125_EAC_MODULE"); then
        add_finding blocker packages r8125.module-missing "r8125 is in use, but [cachyos] has no $R8125_EAC_MODULE" \
            "Without the signed r8125 module the EAC boot may have no wired network. setup refuses."
        return 0
    fi
    add_finding ok packages r8125.module "$R8125_EAC_MODULE $ver is in [cachyos]"
}

_check_nvidia_580xx_module() {
    # Maxwell to Volta: the signed EAC 580xx module must exist in [cachyos],
    # and its nvidia-580xx-utils pin must fit. That package is not in the
    # Arch repositories: when [extra] has it, the pin is compared with it
    # (as nvidia-utils for nvidia-open); otherwise an installed copy (AUR,
    # never replaced by the eac-arch config) must match. Not installed: the
    # [cachyos] build is installed along with the module.
    local ver pin inst repo_ver
    if [ "${GPU_EAC_MODULE:-}" != "$NVIDIA_580XX_EAC_MODULE" ]; then
        return 0
    fi
    if ! syncdb_has_repo cachyos; then
        add_finding info packages nvidia-580xx.module-unknown "Could not look up $NVIDIA_580XX_EAC_MODULE ([cachyos] database not available)" \
            "setup checks it against fresh databases and stops before installing anything if it is missing."
        return 0
    fi
    if ! ver=$(syncdb_version cachyos "$NVIDIA_580XX_EAC_MODULE"); then
        add_finding blocker packages nvidia-580xx.module-missing "This NVIDIA GPU needs $NVIDIA_580XX_EAC_MODULE, but [cachyos] has none" \
            "The EAC kernel loads only the signed NVIDIA module. setup refuses."
        return 0
    fi
    add_finding ok packages nvidia-580xx.module "$NVIDIA_580XX_EAC_MODULE $ver is in [cachyos]"
    if syncdb_has_repo extra; then
        if syncdb_version extra nvidia-580xx-utils >/dev/null; then
            _check_pin "$NVIDIA_580XX_EAC_MODULE" nvidia-580xx-utils extra pin.nvidia-580xx-utils
            return 0
        fi
    fi
    pin=$(syncdb_pin cachyos "$NVIDIA_580XX_EAC_MODULE" nvidia-580xx-utils || true)
    inst=$(pkg_version nvidia-580xx-utils)
    if [ -z "$pin" ]; then
        add_finding info packages pin.nvidia-580xx-utils.unknown "No nvidia-580xx-utils pin found for $NVIDIA_580XX_EAC_MODULE"
        return 0
    fi
    if [ -z "$inst" ]; then
        # The [cachyos] build depends on its lib32 packages, whose own
        # dependencies (lib32-gcc-libs, ...) only [multilib] has.
        if syncdb_field cachyos nvidia-580xx-utils DEPENDS 2>/dev/null | grep -q '^lib32-'; then
            if ! pacman_repo_enabled multilib; then
                add_finding blocker packages nvidia-580xx.multilib "$NVIDIA_580XX_EAC_MODULE needs nvidia-580xx-utils from [cachyos], which needs [multilib]; it is not enabled in /etc/pacman.conf" \
                    "Enable [multilib] (and run pacman -Syu), then run check again. setup stops before installing anything until then."
                return 0
            fi
        fi
        add_finding ok packages pin.nvidia-580xx-utils.ok "$NVIDIA_580XX_EAC_MODULE needs nvidia-580xx-utils=$pin; setup installs it from [cachyos]"
        return 0
    fi
    if pin_matches "$pin" "$inst"; then
        add_finding ok packages pin.nvidia-580xx-utils.ok "$NVIDIA_580XX_EAC_MODULE needs nvidia-580xx-utils=$pin, installed $inst"
        return 0
    fi
    # The [cachyos] build (setup installed it with the module): update
    # upgrades both from [cachyos] in one transaction.
    if _nvidia_580xx_utils_from_cachyos; then
        repo_ver=$(syncdb_version cachyos nvidia-580xx-utils || true)
        if [ -n "$repo_ver" ] && pin_matches "$pin" "$repo_ver"; then
            add_finding info packages pin.nvidia-580xx-utils.cachyos "$NVIDIA_580XX_EAC_MODULE needs nvidia-580xx-utils=$pin; installed $inst is the [cachyos] build, [cachyos] has $repo_ver" \
                "eac-arch update upgrades both from [cachyos] in one transaction (if an older eac-arch set this machine up, update first asks you to confirm where it came from)."
        else
            add_finding warn packages pin.nvidia-580xx-utils.cachyos-mismatch "$NVIDIA_580XX_EAC_MODULE needs nvidia-580xx-utils=$pin, but [cachyos] has ${repo_ver:-none}" \
                "CachyOS has not rebuilt nvidia-580xx-utils yet: wait (usually days). Never force."
        fi
        return 0
    fi
    add_finding blocker packages pin.nvidia-580xx-utils.mismatch "$NVIDIA_580XX_EAC_MODULE needs nvidia-580xx-utils=$pin, but $inst is installed" \
        "pacman cannot install both. Wait until the versions match (the AUR and CachyOS rebuild at different times). Never force."
}

_nvidia_580xx_utils_from_cachyos() {
    # The installed nvidia-580xx-utils came from [cachyos]: recorded by
    # setup (readable as root), or installed with a verified signature and
    # built by the [cachyos] packager. A local (AUR) build never counts.
    cachyos_record_load
    if pkg_local_build nvidia-580xx-utils; then
        return 1
    fi
    if cachyos_recorded nvidia-580xx-utils; then
        return 0
    fi
    pkg_repo_signed_by nvidia-580xx-utils "$(syncdb_field cachyos nvidia-580xx-utils PACKAGER 2>/dev/null | head -n1 || true)"
}

_check_pin() {
    # _check_pin <eac pkg> <dep> <arch repo> <id>
    local pin repo_ver inst
    pin=$(syncdb_pin cachyos "$1" "$2" || true)
    repo_ver=$(syncdb_version "$3" "$2" || true)
    if [ -z "$pin" ]; then
        add_finding info packages "$4.unknown" "No $2 pin found for $1"
        return 0
    fi
    if [ -z "$repo_ver" ]; then
        add_finding info packages "$4.unknown" "$2 not found in [$3]"
        return 0
    fi
    if pin_matches "$pin" "$repo_ver"; then
        add_finding ok packages "$4.ok" "$1 needs $2=$pin, [$3] has $repo_ver"
    else
        add_finding warn packages "$4.mismatch" "$1 needs $2=$pin, but [$3] has $repo_ver" \
            "CachyOS has not rebuilt yet: wait (usually days). Never force (no -dd, --overwrite, IgnorePkg). setup refuses until it matches."
    fi
    inst=$(pkg_version "$2")
    if [ -n "$inst" ]; then
        if [ "$(vercmp "$inst" "$repo_ver")" -lt 0 ]; then
            add_finding info packages "$4.outdated" "Installed $2 $inst is older than [$3] $repo_ver" \
                "setup updates the whole system in the same transaction (no partial upgrade)."
        fi
    fi
}

detect_packages() {
    local area=packages conf sections s src foreign overlap name avail p qi repos

    pkgs_load
    cachyos_record_load

    if conf=$(sys_cat /etc/pacman.conf); then
        sections=$(sed -n 's/^[[:space:]]*\[\([^]]*\)\].*/\1/p' <<< "$conf" | grep -v '^options$' || true)
        for s in $sections; do
            case "$s" in
                cachyos)
                    add_finding warn "$area" pacman.cachyos "[cachyos] is in /etc/pacman.conf" \
                        "AUR packages that also exist in [cachyos] stop updating. setup keeps [cachyos] in a separate config." ;;
                cachyos-*|*-v3|*-v4|*znver4*)
                    add_finding blocker "$area" pacman.cachyos-optimized "CachyOS optimized repository [$s] is enabled" \
                        "eac-arch is for plain Arch; on a CachyOS-based system use eac-setup from cachyos-settings." ;;
            esac
        done
    fi

    # Version pins and AUR overlap need the sync databases.
    repos=(core extra cachyos)
    syncdb_load "${repos[@]}"
    if [ "$SYNCDB_ROOT_OFFLINE" -eq 1 ]; then
        add_finding info "$area" syncdb.root-offline "Running as root: package databases were not downloaded" \
            "Run eac-arch check without sudo to compare the version pins with the current repositories."
    fi
    for p in "${repos[@]}"; do
        src=${SYNCDB_SOURCE[$p]:-}
        case "$src" in
            local) add_finding info "$area" "syncdb.$p.local" "[$p]: using the local copy of the database (may be out of date)" ;;
            '') add_finding info "$area" "syncdb.$p.missing" "[$p]: database not available (offline?); related checks skipped" ;;
        esac
    done
    _check_zfs_module
    _check_r8125_module
    _check_nvidia_580xx_module
    if syncdb_has_repo cachyos; then
        if syncdb_has_repo core; then
            _check_pin systemd-boot-cachyos-signed systemd core pin.systemd
        fi
        if [ "${GPU_EAC_MODULE:-}" = linux-cachyos-eac-nvidia-open ]; then
            if syncdb_has_repo extra; then
                _check_pin linux-cachyos-eac-nvidia-open nvidia-utils extra pin.nvidia-utils
            fi
        fi

        if foreign=$(cmd_output pacman -Qqm 2>/dev/null); then
            overlap=""
            while IFS= read -r name; do
                case " $EAC_PACKAGES " in
                    *" $name "*) continue ;;
                esac
                # Installed from [cachyos] (by setup), not from the AUR.
                if cachyos_recorded "$name"; then
                    continue
                fi
                if pkg_repo_signed_by "$name" "$(syncdb_field cachyos "$name" PACKAGER 2>/dev/null | head -n1 || true)"; then
                    continue
                fi
                if [ -n "$name" ]; then
                    overlap="$overlap $name"
                fi
            done < <(comm -12 <(sort -u <<< "$foreign") <(syncdb_names cachyos))
            if [ -n "$overlap" ]; then
                add_finding info "$area" aur.overlap "AUR packages that also exist in [cachyos]:$overlap" \
                    "They keep updating from the AUR because [cachyos] stays out of /etc/pacman.conf."
            fi
        fi
    fi

    if pkg_installed linux-cachyos-eac; then
        qi=$(cmd_output pacman -Qi linux-cachyos-eac 2>/dev/null || true)
        # Repo packages are installed with a verified signature; a local
        # makepkg build (AUR) shows "Validated By : None".
        if grep -q '^Validated By *: None' <<< "$qi"; then
            add_finding blocker "$area" eac.from-aur "linux-cachyos-eac was built locally (AUR), not signed by CachyOS" \
                "Remove it; setup installs the signed build from [cachyos]."
        fi
    fi
    if pkg_installed linux-cachyos-eac-headers; then
        add_finding warn "$area" eac.headers "linux-cachyos-eac-headers is installed" \
            "Not needed: DKMS modules cannot load in the EAC boot anyway."
    fi
    if [ -f "$(sysfile "$SD_SIGNED")" ]; then
        if ! pkg_installed systemd-boot-cachyos-signed; then
            if ! cmd_output pacman -Qqo "$SD_SIGNED" >/dev/null 2>&1; then
                add_finding warn "$area" sdboot.self-signed "Self-signed $SD_SIGNED not owned by any package" \
                    "It conflicts with systemd-boot-cachyos-signed; eac-setup deletes it. Your own signing setup for it stops being used."
            fi
        fi
    fi

    avail=$(df_field / 2 || true)
    if [ -n "$avail" ]; then
        if [ "$avail" -lt $((1024 * 1024 * 1024)) ]; then
            add_finding blocker "$area" root.space-low "Root file system: only $((avail / 1048576)) MiB free" \
                "Free at least 2 GiB before setup."
        elif [ "$avail" -lt $((2 * 1024 * 1024 * 1024)) ]; then
            add_finding warn "$area" root.space "Root file system: $((avail / 1048576)) MiB free (2 GiB recommended)"
        else
            add_finding ok "$area" root.space "Root file system: $((avail / 1073741824)) GiB free"
        fi
    fi
}
