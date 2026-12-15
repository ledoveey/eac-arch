# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU after setup, with nvidia-580xx-utils built from the AUR
# ("Validated By: None"). [cachyos] has a new module that pins a newer
# nvidia-580xx-utils than the installed one. Normal user.
# Expected: still a blocker (wait for the AUR); a local build is never taken
# for the [cachyos] build.
scenario() {
    fx_nvidia_580xx_desktop
    printf 'nvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q linux-cachyos-eac 7.3.7-3 systemd-boot-cachyos-signed 262.2_1-1 \
        cachyos-eac-signing-key 1-2 linux-cachyos-eac-nvidia-580xx 7.3.7-3 \
        nvidia-580xx-utils 580.196.07-1
    fx_qi nvidia-580xx-utils None
    fx_syncdb cachyos linux-cachyos-eac-nvidia-580xx 7.3.8-1 "linux-cachyos-eac=7.3.8-1" "nvidia-580xx-utils=580.205.01" libglvnd
    fx_syncdb cachyos nvidia-580xx-utils 580.205.01-1
    fx_syncdb_field cachyos nvidia-580xx-utils 580.205.01-1 PACKAGER "$FX_CACHYOS_PACKAGER"
}
