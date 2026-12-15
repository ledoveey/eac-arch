# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (Maxwell to Volta, 580xx branch), nvidia-580xx-dkms and
# nvidia-580xx-utils from the AUR; [cachyos] provides the EAC 580xx module
# and its nvidia-580xx-utils pin matches the installed one. Normal user.
# Expected: ready with changes (the 580xx path is untested, so warnings).
scenario() {
    fx_nvidia_580xx_desktop
    fx_nvidia_580xx_pacman_q 580.196.07-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
