# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Turing GPU with nvidia-580xx-open-dkms and nvidia-580xx-utils, only the
# linux kernel. Normal user.
# Expected: setup replaces nvidia-580xx-open-dkms with the current driver,
# nvidia-open for linux and the EAC open module (a change); no kernel loses
# its NVIDIA driver, so no consent is needed.
scenario() {
    fx_nvidia_turing_desktop
    printf 'nvidia-580xx-open-dkms\nnvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q dkms 3.4.5-1 nvidia-580xx-open-dkms 580.196.07-1 nvidia-580xx-utils 580.196.07-1
}
