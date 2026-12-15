# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# r8125 through DKMS, but [cachyos] has no EAC r8125 module. Normal user.
# Expected: unsupported (setup must not install the EAC kernel without it,
# or the EAC boot may have no wired network).
scenario() {
    fx_r8125_desktop
    fx_dir /var/lib/dkms/r8125/9.016.01/6.18.1-arch1-1/x86_64
    fx_file /proc/modules 'r8125 1028096 0 - Live 0x0000000000000000 (OE)'
    fx_zfs_pacman_q dkms 3.4.5-1 r8125-dkms 9.016.01-1
}
