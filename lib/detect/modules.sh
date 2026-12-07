# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: out-of-tree (DKMS) modules. The EAC boot enforces module
# signatures and has no headers package, so DKMS modules are not built for
# it and would not load. NVIDIA is handled by the gpu detector. For a few
# modules CachyOS ships a signed EAC build, which eac-setup installs.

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
            r8125)
                add_finding info "$area" dkms.r8125 "DKMS r8125: a signed EAC build exists" \
                    "linux-cachyos-eac-r8125 is installed along with the EAC kernel." ;;
            zfs)
                add_finding info "$area" dkms.zfs "DKMS zfs: a signed EAC build exists" \
                    "linux-cachyos-eac-zfs is installed along with the EAC kernel." ;;
            *)
                add_finding warn "$area" "dkms.$mod" "DKMS module '$mod' will not load in the EAC boot" \
                    "Signed modules only and no EAC headers. Your normal boot is unaffected. If it drives your network or disk, the EAC boot will lack it." ;;
        esac
    done
    if [ "$any" -eq 0 ]; then
        add_finding ok "$area" dkms.none "No DKMS modules"
    fi
}
