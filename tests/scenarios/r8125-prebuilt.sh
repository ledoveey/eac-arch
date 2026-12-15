# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# r8125 from a prebuilt package (linux-lts-r8125 style, no DKMS), module
# loaded through /sys/module. [cachyos] has the EAC r8125 module. Normal user.
# Expected: ready with changes; setup installs linux-cachyos-eac-r8125.
scenario() {
    fx_r8125_desktop
    fx_dir /sys/module/r8125
    fx_zfs_pacman_q linux-zen-r8125 9.016.01_6.18.1.zen1-1
    fx_eac_r8125_repo
}
