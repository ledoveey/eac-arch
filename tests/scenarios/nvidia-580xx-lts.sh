# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (580xx branch) with nvidia-580xx-dkms building the module for
# linux and the fallback linux-lts. Normal user.
# Expected: setup replaces nvidia-580xx-dkms with the EAC 580xx module (a
# change), and both kernels lose the NVIDIA driver, since no precompiled
# 580xx module exists for them: one consent line names both.
scenario() {
    fx_nvidia_580xx_desktop
    fx_nvidia_580xx_pacman_q 580.196.07-1 linux-lts 6.18.67-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
