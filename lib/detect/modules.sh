# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: out-of-tree (DKMS) modules. The EAC boot enforces module
# signatures and has no headers package, so DKMS modules are not built for
# it and would not load. NVIDIA is handled by the gpu detector. For a few
# modules CachyOS ships a signed EAC build, which eac-setup installs.

detect_modules() {
    local area=modules out line mod seen=" " any=0

    if ! have_cmd dkms; then
        add_finding ok "$area" dkms.none "No DKMS"
        return 0
    fi
    out=$(cmd_output dkms status 2>/dev/null || true)
    while IFS= read -r line; do
        if [ -z "$line" ]; then
            continue
        fi
        mod=${line%%/*}
        mod=${mod%%,*}
        case "$seen" in
            *" $mod "*) continue ;;
        esac
        seen="$seen$mod "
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
    done <<< "$out"
    if [ "$any" -eq 0 ]; then
        add_finding ok "$area" dkms.none "No DKMS modules"
    fi
}
