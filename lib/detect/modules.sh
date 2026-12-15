# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: out-of-tree (DKMS) modules and ZFS. The EAC boot enforces module
# signatures and has no headers package, so DKMS modules are not built for
# it and would not load. NVIDIA is handled by the gpu detector. For a few
# modules CachyOS ships a signed EAC build, which eac-setup installs.
#
# ZFS is detected on its own, not only through DKMS: a prebuilt module
# (zfs-linux, zfs-linux-lts from archzfs or the AUR) needs the signed EAC
# build just as much, and with the root file system on ZFS the EAC kernel
# cannot boot without it. Runs after detect_boot (mount table, boot loader).

ZFS_EAC_MODULE=linux-cachyos-eac-zfs
ZFS_IN_USE=0
ZFS_SIGNALS=""       # human-readable list of the signals that fired
ZFS_PACKAGES=""      # installed zfs* packages, space separated
ZFS_POOLS=""         # imported pools, space separated
ZFS_ROOT=0           # 1 when / is a ZFS dataset
ZFS_ROOT_DATASET=""

_zfs_signal() {
    ZFS_IN_USE=1
    ZFS_SIGNALS="${ZFS_SIGNALS:+$ZFS_SIGNALS; }$1"
}

detect_zfs() {
    # Read-only. Every source is optional: a missing command, file or mount
    # table only means that signal does not fire.
    local name modules out
    ZFS_IN_USE=0
    ZFS_SIGNALS=""
    ZFS_PACKAGES=""
    ZFS_POOLS=""
    ZFS_ROOT=0
    ZFS_ROOT_DATASET=""

    # 1. Packages: zfs-dkms, zfs-linux, zfs-linux-lts, zfs-utils, ...
    ZFS_PACKAGES=$(for name in "${!PKG_VERSION[@]}"; do
        case "$name" in
            zfs*) printf '%s\n' "$name" ;;
        esac
    done | sort | tr '\n' ' ')
    ZFS_PACKAGES=${ZFS_PACKAGES% }
    if [ -n "$ZFS_PACKAGES" ]; then
        _zfs_signal "packages: $ZFS_PACKAGES"
    fi

    # 2. DKMS tree (also covers a zfs-dkms built outside pacman).
    if [ -d "$(sysfile /var/lib/dkms/zfs)" ]; then
        _zfs_signal "DKMS module zfs"
    fi

    # 3. Kernel module loaded (what lsmod reads, without running it).
    modules=$(sys_cat /proc/modules 2>/dev/null || true)
    if [ -d "$(sysfile /sys/module/zfs)" ]; then
        _zfs_signal "zfs kernel module loaded"
    elif grep -q '^zfs ' <<< "$modules"; then
        _zfs_signal "zfs kernel module loaded"
    fi

    # 4. Imported pools. Only with /dev/zfs present: without it, zpool tries
    # to load the zfs module, and check must not change the system.
    if have_cmd zpool; then
        if [ -e "$(sysfile /dev/zfs)" ]; then
            # A failed run counts as no pools; "no pools available" is
            # printed on stdout even with rc 0.
            if ! out=$(cmd_output zpool list -H -o name 2>/dev/null); then
                out=""
            fi
            ZFS_POOLS=$(awk 'NF && $0 != "no pools available" { print $1 }' <<< "$out" | tr '\n' ' ')
            ZFS_POOLS=${ZFS_POOLS% }
            if [ -n "$ZFS_POOLS" ]; then
                _zfs_signal "imported pools: $ZFS_POOLS"
            fi
        fi
    fi

    # 5. Root file system.
    mount_load
    if [ "$(mount_field / 2)" = zfs ]; then
        ZFS_ROOT=1
        ZFS_ROOT_DATASET=$(mount_field / 3)
        _zfs_signal "root file system on ZFS (${ZFS_ROOT_DATASET:-unknown dataset})"
    fi
}

detect_modules() {
    # Reads the DKMS tree (/var/lib/dkms/<module>/<version>/...) instead of
    # running `dkms status`, which creates temp files and sources dkms.conf.
    local area=modules d mod any=0

    for d in "$(sysfile /var/lib/dkms)"/*/; do
        if [ ! -d "$d" ]; then
            continue
        fi
        mod=$(basename "$d")
        any=1
        case "$mod" in
            nvidia*) ;;
            zfs) ;;   # reported by detect_zfs below
            r8125)
                add_finding info "$area" dkms.r8125 "DKMS r8125: a signed EAC build exists" \
                    "linux-cachyos-eac-r8125 is installed along with the EAC kernel." ;;
            *)
                add_finding warn "$area" "dkms.$mod" "DKMS module '$mod' will not load in the EAC boot" \
                    "Signed modules only and no EAC headers. Your normal boot is unaffected. If it drives your network or disk, the EAC boot will lack it." ;;
        esac
    done
    if [ "$any" -eq 0 ]; then
        add_finding ok "$area" dkms.none "No DKMS modules"
    fi

    detect_zfs
    if [ "$ZFS_IN_USE" -eq 0 ]; then
        add_finding ok "$area" zfs.none "No ZFS in use"
        return 0
    fi
    if pkg_installed "$ZFS_EAC_MODULE"; then
        add_finding ok "$area" zfs.eac-module "ZFS in use; $ZFS_EAC_MODULE is installed" \
            "Detected by: $ZFS_SIGNALS."
    else
        add_finding change "$area" zfs.detected "ZFS in use: setup installs $ZFS_EAC_MODULE with the EAC kernel" \
            "Detected by: $ZFS_SIGNALS. The signed ZFS module for the EAC boot is needed whether your normal kernel uses DKMS or a prebuilt module. setup stops before installing anything if [cachyos] does not provide it."
    fi
    if [ "$ZFS_ROOT" -eq 1 ]; then
        add_finding info "$area" zfs.root "Root file system on ZFS (${ZFS_ROOT_DATASET:-unknown dataset})" \
            "Without $ZFS_EAC_MODULE the EAC kernel cannot mount it. The EAC initramfs uses your mkinitcpio HOOKS, so the zfs hook must be in them."
    fi
    # ZFSBootMenu (often portable, with the ESP unmounted) loads kernels from
    # the boot environment; setup works only with systemd-boot on the ESP.
    if [ "$BOOT_LOADER" = zfsbootmenu ] || [ -z "$BOOT_ESP" ]; then
        add_finding info "$area" zfs.boot-env "ZFS with ZFSBootMenu or without a mounted ESP: eac-arch can only report here" \
            "ZFS detection works without the ESP. setup cannot add the EAC kernel to ZFSBootMenu and cannot run with the ESP unmounted: it installs the EAC kernel and the CachyOS-signed systemd-boot on the ESP mounted at /boot. To use setup, mount the ESP at /boot (with an fstab entry) and boot through systemd-boot; ZFSBootMenu can stay as a fallback with Secure Boot off."
    fi
}
