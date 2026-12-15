# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Turing GPU driven by the 580xx branch (nvidia-580xx-dkms,
# nvidia-580xx-utils, lib32-nvidia-580xx-utils) for linux and linux-zen.
# Normal user.
# Expected: setup replaces nvidia-580xx-dkms with the current driver and the
# EAC open module (a change); linux-zen has no precompiled module and loses
# its NVIDIA driver, which needs consent.
scenario() {
    fx_nvidia_turing_desktop
    printf 'nvidia-580xx-dkms\nnvidia-580xx-utils\nlib32-nvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    fx_nvidia_580xx_pacman_q 580.196.07-1 lib32-nvidia-580xx-utils 580.196.07-1 linux-zen 6.18.1.zen1-1
}
