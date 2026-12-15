# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: GPUs, NVIDIA generation and driver flavour, hybrid graphics.
#
# The EAC boot needs an NVIDIA module signed by CachyOS:
#   linux-cachyos-eac-nvidia-open    Turing and newer (open kernel modules)
#   linux-cachyos-eac-nvidia-580xx   Maxwell to Volta (legacy branch)
# eac-setup picks it from the installed packages ("nvidia-580xx" or
# "nvidia-open"). nvidia-open-dkms, nvidia-580xx-dkms and
# nvidia-580xx-open-dkms conflict with it (NVIDIA-MODULE); the precompiled
# nvidia-open / nvidia-open-lts do not.
#
# Replacing a DKMS package leaves every kernel without a precompiled module
# without the NVIDIA driver: on Turing and newer all but linux and
# linux-lts (nvidia-open, nvidia-open-lts), on Maxwell to Volta every Arch
# kernel (no precompiled 580xx module exists for them). Those kernels are in
# GPU_KERNELS_WITHOUT_NVIDIA; setup and update need consent for them
# (nvidia_kernels_consent in setup.sh).

GPU_NVIDIA=0
GPU_NVIDIA_GEN=""     # turing+ | maxwell-volta | old
GPU_NVIDIA_NAME=""
GPU_EAC_MODULE=""     # package the EAC boot needs, if any
GPU_KERNELS_WITHOUT_NVIDIA=""  # kernels that lose their NVIDIA module, space separated
NVIDIA_580XX_EAC_MODULE=linux-cachyos-eac-nvidia-580xx
NVIDIA_OPEN_EAC_MODULE=linux-cachyos-eac-nvidia-open
NVIDIA_ACCEPT_FLAG=--accept-kernels-without-nvidia
# DKMS packages of the 580xx branch. Both conflict with NVIDIA-MODULE
# (cachyos.db 2026-12-07); nvidia-580xx-open-dkms also provides and conflicts
# with nvidia-open and nvidia-open-dkms.
NVIDIA_580XX_DKMS="nvidia-580xx-dkms nvidia-580xx-open-dkms"
# 580xx user-space packages and their counterparts of the current branch,
# which linux-cachyos-eac-nvidia-open needs (nvidia-utils=<pin>). Each 580xx
# package conflicts with its counterpart.
NVIDIA_580XX_USERSPACE="nvidia-580xx-utils:nvidia-utils lib32-nvidia-580xx-utils:lib32-nvidia-utils opencl-nvidia-580xx:opencl-nvidia lib32-opencl-nvidia-580xx:lib32-opencl-nvidia nvidia-580xx-settings:nvidia-settings libxnvctrl-580xx:libxnvctrl"

# Packages of the current NVIDIA branch. On Maxwell to Volta they cannot
# stay next to the EAC 580xx module: it needs nvidia-580xx-utils, which
# conflicts with nvidia-utils (and the [cachyos] build pulls opencl and
# lib32 580xx packages that conflict with the current ones); the module
# packages depend on nvidia-utils=<current>. The current branch no longer
# supports these GPUs, and nvidia-dkms is gone from [extra] (cachyos.db and
# extra.db, 2026-12-07), so there is no clear replacement to pick for the
# user: check reports a blocker and setup and update refuse.
NVIDIA_CURRENT_BRANCH="nvidia-utils lib32-nvidia-utils nvidia-dkms nvidia nvidia-lts nvidia-open-dkms nvidia-open nvidia-open-lts"

nvidia_current_on_legacy() {
    # Installed current-branch packages that conflict with the EAC 580xx
    # module, space separated.
    local p out=""
    for p in $NVIDIA_CURRENT_BRANCH; do
        if pkg_installed "$p"; then
            out="$out $p"
        fi
    done
    # Without an installed nvidia-580xx-utils, the [cachyos] one comes with
    # opencl-nvidia-580xx and lib32-opencl-nvidia-580xx.
    if ! pkg_installed nvidia-580xx-utils; then
        for p in opencl-nvidia lib32-opencl-nvidia; do
            if pkg_installed "$p"; then
                out="$out $p"
            fi
        done
    fi
    printf '%s' "${out# }"
}

nvidia_580xx_dkms_pkgs() {
    # Installed 580xx DKMS packages, one per line.
    local p
    for p in $NVIDIA_580XX_DKMS; do
        if pkg_installed "$p"; then
            printf '%s\n' "$p"
        fi
    done
}

nvidia_installed_kernels() {
    # Installed kernels, one per line: the Arch kernel packages, plus every
    # other kernel with a module tree (/usr/lib/modules/<version>/pkgbase),
    # such as linux-xanmod or linux-cachyos from the AUR. The DKMS module
    # was built for those too and goes away with the DKMS package. The EAC
    # kernel is left out.
    local d base
    {
        pkg_kernels
        for d in "$(sysfile /usr/lib/modules)"/*; do
            if [ ! -f "$d/pkgbase" ]; then
                continue
            fi
            base=$(head -n1 -- "$d/pkgbase" 2>/dev/null || true)
            case "$base" in
                ""|*[!a-zA-Z0-9._+-]*|linux-cachyos-eac|linux-cachyos-eac-*) ;;
                *) printf '%s\n' "$base" ;;
            esac
        done
    } | sort -u
}

nvidia_kernels_with_precompiled() {
    # Installed kernels that get precompiled open modules (nvidia-open,
    # nvidia-open-lts), comma separated, or "none of your kernels".
    local k out=""
    for k in $(nvidia_installed_kernels); do
        case "$k" in
            linux|linux-lts) out="$out, $k" ;;
        esac
    done
    out=${out#, }
    printf '%s' "${out:-none of your kernels}"
}

nvidia_kernels_without_precompiled() {
    # nvidia_kernels_without_precompiled <precompiled-for kernels...>:
    # installed kernels (nvidia_installed_kernels) not in the list, space
    # separated.
    local k out=""
    for k in $(nvidia_installed_kernels); do
        case " $* " in
            *" $k "*) ;;
            *) out="$out $k" ;;
        esac
    done
    printf '%s' "${out# }"
}

nvidia_generation() {
    # nvidia_generation <pci device id, e.g. 0x2489>: approximate generation
    # from the PCI device ID range. Turing starts at 0x1e00; Maxwell at 0x1340.
    local id=$(( $1 ))
    if [ "$id" -ge $((0x1e00)) ]; then
        printf 'turing+'
    elif [ "$id" -ge $((0x1340)) ]; then
        printf 'maxwell-volta'
    else
        printf 'old'
    fi
}

detect_gpu() {
    local area=gpu d class vendor device count=0 laptop=0 chassis k flavour dkms580 current lib32

    GPU_KERNELS_WITHOUT_NVIDIA=""

    for d in "$(sysfile /sys/bus/pci/devices)"/*; do
        if [ ! -f "$d/class" ]; then
            continue
        fi
        class=$(cat -- "$d/class")
        case "$class" in
            0x0300*|0x0302*|0x0380*) ;;
            *) continue ;;
        esac
        vendor=$(cat -- "$d/vendor")
        device=$(cat -- "$d/device")
        count=$((count + 1))
        case "$vendor" in
            0x10de)
                GPU_NVIDIA=1
                GPU_NVIDIA_GEN=$(nvidia_generation "$device")
                GPU_NVIDIA_NAME="NVIDIA [10de:${device#0x}]" ;;
            0x8086)
                add_finding info "$area" gpu.intel "Intel GPU [8086:${device#0x}]" ;;
            0x1002)
                add_finding info "$area" gpu.amd "AMD GPU [1002:${device#0x}]" \
                    "amdgpu is in-tree and signed; nothing to change." ;;
        esac
    done
    if [ "$count" -eq 0 ]; then
        add_finding info "$area" gpu.none "No GPU found on the PCI bus"
    fi

    if [ "$GPU_NVIDIA" -eq 0 ]; then
        return 0
    fi

    chassis=$(sys_first_line /sys/class/dmi/id/chassis_type || true)
    case "$chassis" in
        8|9|10|14|31|32) laptop=1 ;;
    esac
    if [ "$count" -gt 1 ]; then
        if [ "$laptop" -eq 1 ]; then
            add_finding warn "$area" gpu.hybrid "Hybrid graphics laptop (iGPU + NVIDIA)" \
                "The EAC boot uses the same PRIME setup; tested on one AMD + NVIDIA laptop, other combinations not yet."
        else
            add_finding info "$area" gpu.multi "More than one GPU"
        fi
    fi

    case "$GPU_NVIDIA_GEN" in
        turing+)
            add_finding ok "$area" nvidia.turing "$GPU_NVIDIA_NAME, Turing or newer (open modules)"
            GPU_EAC_MODULE=$NVIDIA_OPEN_EAC_MODULE ;;
        maxwell-volta)
            add_finding warn "$area" nvidia.legacy "$GPU_NVIDIA_NAME, Maxwell to Volta (580xx branch)" \
                "Needs linux-cachyos-eac-nvidia-580xx; this path is not tested yet."
            GPU_EAC_MODULE=$NVIDIA_580XX_EAC_MODULE ;;
        old)
            add_finding warn "$area" nvidia.old "$GPU_NVIDIA_NAME, older than Maxwell" \
                "No signed NVIDIA module exists for it; the EAC boot would use nouveau." ;;
    esac

    flavour=""
    for k in nvidia-open-dkms nvidia-open nvidia-open-lts nvidia-580xx-dkms nvidia-580xx-open-dkms nvidia-dkms nvidia nvidia-lts; do
        if pkg_installed "$k"; then
            flavour="$flavour $k"
        fi
    done
    flavour=${flavour# }

    if [ "$GPU_NVIDIA_GEN" = maxwell-volta ]; then
        current=$(nvidia_current_on_legacy)
        if [ -n "$current" ]; then
            add_finding blocker "$area" nvidia.legacy-current "Current NVIDIA driver branch on a Maxwell to Volta GPU: $current" \
                "The EAC boot needs $NVIDIA_580XX_EAC_MODULE and nvidia-580xx-utils, which conflict with these packages, and the current branch no longer supports this GPU. Switch to the 580xx branch first (for example nvidia-580xx-dkms and nvidia-580xx-utils from the AUR), reboot and run check again. setup refuses until then; nothing is changed."
            return 0
        fi
    fi

    case " $flavour " in
        *" nvidia-open-dkms "*)
            add_finding change "$area" nvidia.dkms "nvidia-open-dkms conflicts with the EAC NVIDIA module (NVIDIA-MODULE)" \
                "setup replaces it in the same transaction with precompiled modules for: $(nvidia_kernels_with_precompiled)"
            GPU_KERNELS_WITHOUT_NVIDIA=$(nvidia_kernels_without_precompiled linux linux-lts) ;;
        *" nvidia-open "*|*" nvidia-open-lts "*)
            add_finding ok "$area" nvidia.precompiled "Precompiled open NVIDIA modules ($flavour)" ;;
        *" nvidia-580xx-dkms "*|*" nvidia-580xx-open-dkms "*)
            dkms580=$(nvidia_580xx_dkms_pkgs | tr '\n' ' ')
            dkms580=${dkms580% }
            if [ "$GPU_EAC_MODULE" = "$NVIDIA_580XX_EAC_MODULE" ]; then
                # Neither Arch nor [cachyos] has a precompiled 580xx module
                # for linux, linux-lts and the other Arch kernels.
                add_finding change "$area" nvidia.580xx-dkms "$dkms580 conflicts with the EAC NVIDIA module (NVIDIA-MODULE)" \
                    "setup replaces it with $NVIDIA_580XX_EAC_MODULE in the same transaction"
                GPU_KERNELS_WITHOUT_NVIDIA=$(nvidia_kernels_without_precompiled)
            elif [ "$GPU_EAC_MODULE" = "$NVIDIA_OPEN_EAC_MODULE" ]; then
                # Turing and newer: the EAC module for them is built for the
                # current branch, not for 580xx.
                add_finding change "$area" nvidia.580xx-dkms "$dkms580 conflicts with the EAC NVIDIA module (NVIDIA-MODULE)" \
                    "setup replaces it and the 580xx user-space packages in the same transaction with the current driver ($NVIDIA_OPEN_EAC_MODULE, nvidia-utils) and precompiled modules for: $(nvidia_kernels_with_precompiled)"
                GPU_KERNELS_WITHOUT_NVIDIA=$(nvidia_kernels_without_precompiled linux linux-lts)
            else
                add_finding warn "$area" nvidia.580xx-dkms "$dkms580 installed" \
                    "Untested with this GPU; no signed NVIDIA module exists for it."
            fi ;;
        *" nvidia-dkms "*|*" nvidia "*|*" nvidia-lts "*)
            if [ "$GPU_NVIDIA_GEN" = turing+ ]; then
                add_finding change "$area" nvidia.closed "Proprietary (closed) NVIDIA modules ($flavour)" \
                    "setup switches to the open modules, which the EAC NVIDIA module requires."
                case " $flavour " in
                    *" nvidia-dkms "*)
                        GPU_KERNELS_WITHOUT_NVIDIA=$(nvidia_kernels_without_precompiled linux linux-lts) ;;
                esac
            else
                add_finding warn "$area" nvidia.closed-legacy "NVIDIA driver flavour $flavour" \
                    "Untested combination."
            fi ;;
        *)
            if [ -n "$GPU_EAC_MODULE" ] && pkg_installed "$GPU_EAC_MODULE"; then
                # After setup replaced a 580xx DKMS package: only the EAC
                # kernel has an NVIDIA module.
                add_finding info "$area" nvidia.eac-only "NVIDIA driver only in the EAC boot ($GPU_EAC_MODULE)" \
                    "Your other kernels have no NVIDIA module and use nouveau."
            else
                add_finding warn "$area" nvidia.nouveau "No NVIDIA driver package installed (nouveau)" \
                    "The EAC boot would use nouveau too."
            fi ;;
    esac

    # 580xx on Turing: the 32-bit 580xx packages are swapped for
    # lib32-nvidia-utils / lib32-opencl-nvidia, which only [multilib] has.
    if [ "$GPU_EAC_MODULE" = "$NVIDIA_OPEN_EAC_MODULE" ]; then
        if [ -n "$(nvidia_580xx_dkms_pkgs)" ]; then
            lib32=""
            for k in lib32-nvidia-580xx-utils lib32-opencl-nvidia-580xx; do
                if pkg_installed "$k"; then
                    lib32="$lib32 $k"
                fi
            done
            lib32=${lib32# }
            if [ -n "$lib32" ]; then
                if ! pacman_repo_enabled multilib; then
                    add_finding blocker "$area" nvidia.580xx-multilib "Replacing $lib32 needs [multilib], which is not enabled in /etc/pacman.conf" \
                        "The swap to the current driver installs their lib32 counterparts from [multilib]; without it the transaction fails. Enable [multilib] (and run pacman -Syu), or remove $lib32 if you do not need 32-bit applications, then run check again. setup refuses until then; nothing is changed."
                fi
            fi
        fi
    fi

    if [ -n "$GPU_KERNELS_WITHOUT_NVIDIA" ]; then
        add_finding consent "$area" nvidia.kernels-without-nvidia \
            "These kernels lose their NVIDIA driver (no precompiled module after the replacement): ${GPU_KERNELS_WITHOUT_NVIDIA// /, }" \
            "setup asks for your consent before changing anything; without a terminal it stops unless you pass $NVIDIA_ACCEPT_FLAG"
    fi
}
