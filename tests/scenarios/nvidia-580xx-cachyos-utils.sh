# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Pascal GPU after setup, which installed nvidia-580xx-utils from [cachyos]
# along with the EAC 580xx module. [cachyos] has moved on to a new module
# that pins the new nvidia-580xx-utils, also in [cachyos]. Normal user (the
# record of setup is root only).
# Expected: no "AUR mismatch" blocker: the installed nvidia-580xx-utils is
# the signed [cachyos] build, and update upgrades it with the module.
scenario() {
    fx_nvidia_580xx_desktop
    printf 'nvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q linux-cachyos-eac 7.3.7-3 systemd-boot-cachyos-signed 262.2_1-1 \
        cachyos-eac-signing-key 1-2 linux-cachyos-eac-nvidia-580xx 7.3.7-3 \
        nvidia-580xx-utils 580.196.07-2
    fx_qi nvidia-580xx-utils Signature "$FX_CACHYOS_PACKAGER"
    fx_syncdb cachyos linux-cachyos-eac-nvidia-580xx 7.3.8-1 "linux-cachyos-eac=7.3.8-1" "nvidia-580xx-utils=580.205.01" libglvnd
    fx_syncdb cachyos nvidia-580xx-utils 580.205.01-1
    fx_syncdb_field cachyos nvidia-580xx-utils 580.205.01-1 PACKAGER "$FX_CACHYOS_PACKAGER"
}
