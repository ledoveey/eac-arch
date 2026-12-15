# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Volta-era GPU (here the Pascal fixture) with the current open modules
# from [extra] (nvidia-open, nvidia-utils, lib32-nvidia-utils). Normal user.
# Expected: blocker, not "setup replaces nvidia-open-dkms": the EAC module
# for this GPU is the 580xx one, which conflicts with the current branch.
scenario() {
    fx_nvidia_580xx_desktop
    printf '' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q nvidia-open 620.85.02-2 nvidia-utils 620.85.02-1 lib32-nvidia-utils 620.85.02-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
