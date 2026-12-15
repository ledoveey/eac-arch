# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: out-of-tree (DKMS) modules, ZFS and r8125. The EAC boot enforces module
# signatures and has no headers package, so DKMS modules are not built for
# it and would not load. NVIDIA is handled by the gpu detector. For a few
# modules CachyOS ships a signed EAC build, which eac-setup installs.
#
# ZFS is detected on its own, not only through DKMS: a prebuilt module
# (zfs-linux, zfs-linux-lts from archzfs or the AUR) needs the signed EAC
# build just as much, and with the root file system on ZFS the EAC kernel
# cannot boot without it. Runs after detect_boot (mount table, boot loader).
#
# r8125 (the out-of-tree Realtek RTL8125 2.5 GbE driver) is detected the same
# way: from DKMS, a prebuilt package (r8125, linux-*-r8125) or the loaded
# module. Without the signed EAC build the EAC boot has no wired network.
# The in-kernel r8169 driver also handles the RTL8125; that needs nothing.

ZFS_EAC_MODULE=linux-cachyos-eac-zfs
ZFS_IN_USE=0
ZFS_SIGNALS=""       # human-readable list of the signals that fired
ZFS_PACKAGES=""      # installed zfs* packages, space separated
ZFS_POOLS=""         # imported pools, space separated
ZFS_ROOT=0           # 1 when / is a ZFS dataset
ZFS_ROOT_DATASET=""

R8125_EAC_MODULE=linux-cachyos-eac-r8125
R8125_IN_USE=0
R8125_SIGNALS=""     # human-readable list of the signals that fired
R8125_PACKAGES=""    # installed r8125 packages, space separated
R8125_R8169=0        # 1 when an RTL8125 is driven by the in-kernel r8169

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

_r8125_signal() {
    R8125_IN_USE=1
    R8125_SIGNALS="${R8125_SIGNALS:+$R8125_SIGNALS; }$1"
}

detect_r8125() {
    # Read-only. Every source is optional: a missing file or package list
    # only means that signal does not fire.
    local name modules d driver
    R8125_IN_USE=0
    R8125_SIGNALS=""
    R8125_PACKAGES=""
    R8125_R8169=0

    # 1. Packages: r8125, r8125-dkms, linux-*-r8125 (prebuilt for a kernel).
    # The EAC module itself is the result of this check, not a signal.
    R8125_PACKAGES=$(for name in "${!PKG_VERSION[@]}"; do
        case "$name" in
            "$R8125_EAC_MODULE") ;;
            r8125|r8125-*|linux-*-r8125) printf '%s\n' "$name" ;;
        esac
    done | sort | tr '\n' ' ')
    R8125_PACKAGES=${R8125_PACKAGES% }
    if [ -n "$R8125_PACKAGES" ]; then
        _r8125_signal "packages: $R8125_PACKAGES"
    fi

    # 2. DKMS tree (also covers an r8125 built outside pacman).
    if [ -d "$(sysfile /var/lib/dkms/r8125)" ]; then
        _r8125_signal "DKMS module r8125"
    fi

    # 3. Kernel module loaded (what lsmod reads, without running it).
    modules=$(sys_cat /proc/modules 2>/dev/null || true)
    if [ -d "$(sysfile /sys/module/r8125)" ]; then
        _r8125_signal "r8125 kernel module loaded"
    elif grep -q '^r8125 ' <<< "$modules"; then
        _r8125_signal "r8125 kernel module loaded"
    fi

    if [ "$R8125_IN_USE" -eq 1 ]; then
        return 0
    fi
    # Not a signal: an RTL8125 (10ec:8125, 10ec:3000) bound to the in-kernel
    # r8169 driver works in the EAC boot as it is.
    for d in "$(sysfile /sys/bus/pci/devices)"/*; do
        if [ ! -f "$d/vendor" ] || [ ! -f "$d/device" ]; then
            continue
        fi
        if [ "$(cat -- "$d/vendor")" != 0x10ec ]; then
            continue
        fi
        case "$(cat -- "$d/device")" in
            0x8125|0x3000) ;;
            *) continue ;;
        esac
        driver=""
        if [ -L "$d/driver" ]; then
            driver=$(basename -- "$(readlink -- "$d/driver")")
        fi
        if [ "$driver" = r8169 ]; then
            R8125_R8169=1
        elif [ -z "$driver" ]; then
            if [ -d "$(sysfile /sys/module/r8169)" ] || grep -q '^r8169 ' <<< "$modules"; then
                R8125_R8169=1
            fi
        fi
    done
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
            r8125) ;; # reported by detect_r8125 below
            *)
                add_finding warn "$area" "dkms.$mod" "DKMS module '$mod' will not load in the EAC boot" \
                    "Signed modules only and no EAC headers. Your normal boot is unaffected. If it drives your network or disk, the EAC boot will lack it." ;;
        esac
    done
    if [ "$any" -eq 0 ]; then
        add_finding ok "$area" dkms.none "No DKMS modules"
    fi

    _report_r8125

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

_report_r8125() {
    local area=modules
    detect_r8125
    if [ "$R8125_IN_USE" -eq 0 ]; then
        add_finding ok "$area" r8125.none "No out-of-tree r8125 driver in use"
        if [ "$R8125_R8169" -eq 1 ]; then
            add_finding info "$area" r8125.r8169 "Realtek RTL8125 driven by the in-kernel r8169 driver" \
                "r8169 is part of the EAC kernel; linux-cachyos-eac-r8125 is not needed."
        fi
        return 0
    fi
    if pkg_installed "$R8125_EAC_MODULE"; then
        add_finding ok "$area" r8125.eac-module "r8125 in use; $R8125_EAC_MODULE is installed" \
            "Detected by: $R8125_SIGNALS."
    else
        add_finding change "$area" r8125.detected "r8125 in use: setup installs $R8125_EAC_MODULE with the EAC kernel" \
            "Detected by: $R8125_SIGNALS. Without the signed r8125 module the EAC boot may have no wired network. setup stops before installing anything if [cachyos] does not provide it."
    fi
}
