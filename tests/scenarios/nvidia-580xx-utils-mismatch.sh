# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (580xx branch): the EAC 580xx module pins another
# nvidia-580xx-utils than the one installed from the AUR. Normal user.
# Expected: unsupported (pacman cannot install both; wait, never force).
scenario() {
    fx_nvidia_580xx_desktop
    fx_nvidia_580xx_pacman_q 580.182.01-1
    fx_eac_nvidia_580xx_repo 580.196.07
}
