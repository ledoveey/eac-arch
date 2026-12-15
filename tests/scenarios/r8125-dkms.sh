# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# r8125 through DKMS: r8125-dkms installed, built in the DKMS tree, module
# loaded for the RTL8125. [cachyos] has the EAC r8125 module. Normal user.
# Expected: ready with changes; setup installs linux-cachyos-eac-r8125.
scenario() {
    fx_r8125_desktop
    fx_dir /var/lib/dkms/r8125/9.016.01/6.18.1-arch1-1/x86_64
    fx_file /proc/modules 'r8125 1028096 0 - Live 0x0000000000000000 (OE)'
    fx_zfs_pacman_q dkms 3.4.5-1 r8125-dkms 9.016.01-1
    fx_eac_r8125_repo
}
