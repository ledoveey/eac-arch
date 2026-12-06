# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: distribution, architecture, virtualisation.

detect_system() {
    local area=system os id="" like="" arch virt=""

    if os=$(sys_cat /etc/os-release); then
        id=$(sed -n 's/^ID=//p' <<< "$os" | tr -d '"')
        like=$(sed -n 's/^ID_LIKE=//p' <<< "$os" | tr -d '"')
    fi
    case "$id" in
        arch)
            add_finding ok "$area" os.arch "Arch Linux" ;;
        cachyos)
            add_finding blocker "$area" os.cachyos "This is CachyOS" \
                "Use eac-setup from cachyos-settings; eac-arch is for plain Arch." ;;
        *)
            case " $like " in
                *" arch "*)
                    add_finding warn "$area" os.derivative "Arch-based distribution '$id' (untested)" \
                        "eac-arch is developed and tested on plain Arch." ;;
                *)
                    add_finding blocker "$area" os.other "Not Arch Linux (ID=${id:-unknown})" ;;
            esac ;;
    esac

    arch=$(cmd_output uname -m)
    if [ "$arch" = x86_64 ]; then
        add_finding ok "$area" arch.x86_64 "x86_64"
    else
        add_finding blocker "$area" arch.other "Architecture $arch (the EAC kernel is x86_64 only)"
    fi

    if have_cmd systemd-detect-virt; then
        if virt=$(cmd_output systemd-detect-virt 2>/dev/null); then
            :
        fi
        if [ -n "$virt" ]; then
            if [ "$virt" != none ]; then
                add_finding blocker "$area" virt.vm "Running in a virtual machine or container ($virt)" \
                    "EAC Linux v2 needs real hardware with its own TPM and firmware."
            fi
        fi
    fi
}
