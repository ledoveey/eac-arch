# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Turing GPU on nvidia-580xx-dkms with lib32-nvidia-580xx-utils, and
# [multilib] not enabled in /etc/pacman.conf. Normal user.
# Expected: blocker. The swap to the current driver replaces
# lib32-nvidia-580xx-utils with lib32-nvidia-utils, which only [multilib]
# has: setup's transaction would fail half way.
scenario() {
    fx_nvidia_turing_desktop
    printf 'nvidia-580xx-dkms\nnvidia-580xx-utils\nlib32-nvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    fx_nvidia_580xx_pacman_q 580.196.07-1 lib32-nvidia-580xx-utils 580.196.07-1
    printf '[options]\nArchitecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n#[multilib]\n#Include = /etc/pacman.d/mirrorlist\n' \
        | fx_file /etc/pacman.conf
}
