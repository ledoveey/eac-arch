# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: GPUs, NVIDIA generation and driver flavour, hybrid graphics.
#
# The EAC boot needs an NVIDIA module signed by CachyOS:
#   linux-cachyos-eac-nvidia-open    Turing and newer (open kernel modules)
#   linux-cachyos-eac-nvidia-580xx   Maxwell to Volta (legacy branch)
# eac-setup picks it from the installed packages ("nvidia-580xx" or
# "nvidia-open"). nvidia-open-dkms and nvidia-580xx-dkms conflict with it
# (NVIDIA-MODULE); the precompiled nvidia-open / nvidia-open-lts do not.

GPU_NVIDIA=0
GPU_NVIDIA_GEN=""     # turing+ | maxwell-volta | old
GPU_NVIDIA_NAME=""
GPU_EAC_MODULE=""     # package the EAC boot needs, if any
NVIDIA_580XX_EAC_MODULE=linux-cachyos-eac-nvidia-580xx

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
    local area=gpu d class vendor device count=0 laptop=0 chassis k flavour kernels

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
            GPU_EAC_MODULE=linux-cachyos-eac-nvidia-open ;;
        maxwell-volta)
            add_finding warn "$area" nvidia.legacy "$GPU_NVIDIA_NAME, Maxwell to Volta (580xx branch)" \
                "Needs linux-cachyos-eac-nvidia-580xx; this path is not tested yet."
            GPU_EAC_MODULE=$NVIDIA_580XX_EAC_MODULE ;;
        old)
            add_finding warn "$area" nvidia.old "$GPU_NVIDIA_NAME, older than Maxwell" \
                "No signed NVIDIA module exists for it; the EAC boot would use nouveau." ;;
    esac

    flavour=""
    for k in nvidia-open-dkms nvidia-open nvidia-open-lts nvidia-580xx-dkms nvidia-dkms nvidia nvidia-lts; do
        if pkg_installed "$k"; then
            flavour="$flavour $k"
        fi
    done
    flavour=${flavour# }

    case " $flavour " in
        *" nvidia-open-dkms "*)
            kernels=$(pkg_kernels | tr '\n' ' ')
            add_finding change "$area" nvidia.dkms "nvidia-open-dkms conflicts with the EAC NVIDIA module (NVIDIA-MODULE)" \
                "setup replaces it in the same transaction with precompiled modules for: ${kernels% }"
            for k in $(pkg_kernels); do
                case "$k" in
                    linux|linux-lts) ;;
                    *) add_finding warn "$area" "nvidia.no-precompiled.$k" \
                        "No precompiled NVIDIA module for $k; it would boot without the NVIDIA driver" ;;
                esac
            done ;;
        *" nvidia-open "*|*" nvidia-open-lts "*)
            add_finding ok "$area" nvidia.precompiled "Precompiled open NVIDIA modules ($flavour)" ;;
        *" nvidia-580xx-dkms "*)
            if [ "$GPU_EAC_MODULE" = "$NVIDIA_580XX_EAC_MODULE" ]; then
                # Neither Arch nor [cachyos] has a precompiled 580xx module
                # for linux, linux-lts and the other Arch kernels.
                add_finding change "$area" nvidia.580xx-dkms "nvidia-580xx-dkms conflicts with the EAC NVIDIA module (NVIDIA-MODULE)" \
                    "setup replaces it with $NVIDIA_580XX_EAC_MODULE in the same transaction"
                for k in $(pkg_kernels); do
                    add_finding warn "$area" "nvidia.no-precompiled.$k" \
                        "No precompiled NVIDIA 580xx module for $k; it would boot without the NVIDIA driver"
                done
            else
                add_finding warn "$area" nvidia.580xx-dkms "nvidia-580xx-dkms installed" \
                    "Untested with linux-cachyos-eac-nvidia-580xx."
            fi ;;
        *" nvidia-dkms "*|*" nvidia "*|*" nvidia-lts "*)
            if [ "$GPU_NVIDIA_GEN" = turing+ ]; then
                add_finding change "$area" nvidia.closed "Proprietary (closed) NVIDIA modules ($flavour)" \
                    "setup switches to the open modules, which the EAC NVIDIA module requires."
            else
                add_finding warn "$area" nvidia.closed-legacy "NVIDIA driver flavour $flavour" \
                    "Untested combination."
            fi ;;
        *)
            add_finding warn "$area" nvidia.nouveau "No NVIDIA driver package installed (nouveau)" \
                "The EAC boot would use nouveau too." ;;
    esac
}
