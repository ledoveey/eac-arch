# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (580xx branch), no nvidia-580xx-utils installed, and [extra]
# provides nvidia-580xx-utils at a newer version than the EAC module pins:
# compared like nvidia-utils for nvidia-open. Normal user.
# Expected: ready with changes; the pin mismatch is a warning (wait for CachyOS).
scenario() {
    fx_nvidia_580xx_desktop
    printf '' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q
    fx_syncdb extra nvidia-580xx-utils 580.205.01-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
