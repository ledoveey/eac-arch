# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU without any NVIDIA package, [multilib] not enabled. The EAC
# 580xx module would bring nvidia-580xx-utils from [cachyos], which depends
# on its lib32 packages (cachyos.db 2026-12-07). Normal user.
# Expected: blocker instead of a transaction that fails half way.
scenario() {
    fx_nvidia_580xx_desktop
    printf '' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q
    fx_eac_nvidia_580xx_repo 580.196.07
    fx_syncdb cachyos nvidia-580xx-utils 580.196.07-2 libglvnd "opencl-nvidia-580xx=580.196.07" "lib32-nvidia-580xx-utils=580.196.07"
    printf '[options]\nArchitecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n' \
        | fx_file /etc/pacman.conf
}
