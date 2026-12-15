# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (580xx branch) with nvidia-580xx-open-dkms (conflicts with
# NVIDIA-MODULE like nvidia-580xx-dkms) and nvidia-580xx-utils. Normal user.
# Expected: setup replaces nvidia-580xx-open-dkms with the EAC 580xx module
# (a change); linux loses its NVIDIA driver, which needs consent.
scenario() {
    fx_nvidia_580xx_desktop
    printf 'nvidia-580xx-open-dkms\nnvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q dkms 3.4.5-1 nvidia-580xx-open-dkms 580.196.07-1 nvidia-580xx-utils 580.196.07-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
