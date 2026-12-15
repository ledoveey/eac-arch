# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (580xx branch), but [cachyos] has no EAC 580xx module.
# Normal user.
# Expected: unsupported (setup must not install the EAC kernel without it).
scenario() {
    fx_nvidia_580xx_desktop
    fx_nvidia_580xx_pacman_q 580.196.07-1
}
