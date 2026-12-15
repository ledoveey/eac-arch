# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU after setup: nvidia-580xx-dkms was replaced by the EAC 580xx
# module. Normal user.
# Expected: no "nouveau in the EAC boot" warning; the driver is noted as
# present only in the EAC boot.
scenario() {
    fx_nvidia_580xx_desktop
    fx_nvidia_580xx_pacman_q 580.196.07-1 linux-cachyos-eac 7.3.7-3 \
        systemd-boot-cachyos-signed 262.2_1-1 cachyos-eac-signing-key 1-2 \
        linux-cachyos-eac-nvidia-580xx 7.3.7-3
    sed -i '/^nvidia-580xx-dkms /d' "$FX_CMD/pacman_-Q.out"
    fx_eac_nvidia_580xx_repo 580.196.07
}
