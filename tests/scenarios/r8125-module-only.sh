# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# r8125 seen only as a loaded module: no r8125 package, no DKMS tree (built
# by hand). [cachyos] has the EAC r8125 module. Normal user.
# Expected: ready with changes; setup installs linux-cachyos-eac-r8125.
scenario() {
    fx_r8125_desktop
    fx_file /proc/modules 'r8125 1028096 0 - Live 0x0000000000000000 (OE)'
    fx_zfs_pacman_q
    fx_eac_r8125_repo
}
