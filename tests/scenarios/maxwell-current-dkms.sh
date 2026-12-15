# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (Maxwell to Volta) still on the current driver branch:
# nvidia-dkms (no longer in [extra], left from an older install) and
# nvidia-utils. Normal user.
# Expected: blocker. The EAC 580xx module needs nvidia-580xx-utils, which
# conflicts with nvidia-utils; setup must refuse before changing anything
# instead of failing in its pacman transaction.
scenario() {
    fx_nvidia_580xx_desktop
    printf 'nvidia-dkms\n' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q dkms 3.4.5-1 nvidia-dkms 580.105.08-1 nvidia-utils 580.105.08-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
