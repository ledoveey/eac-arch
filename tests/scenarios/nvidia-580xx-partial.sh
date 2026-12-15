# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU (580xx branch): the EAC kernel, signed systemd-boot and signing
# key are installed, but linux-cachyos-eac-nvidia-580xx is not. Normal user.
# Expected: the state reports the module as missing.
scenario() {
    fx_nvidia_580xx_desktop
    fx_nvidia_580xx_pacman_q 580.196.07-1 linux-cachyos-eac 7.3.7-3 \
        systemd-boot-cachyos-signed 262.2_1-1 cachyos-eac-signing-key 1-2
    fx_eac_nvidia_580xx_repo 580.196.07
}
