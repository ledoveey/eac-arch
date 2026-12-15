# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Root on ZFS with a prebuilt module (zfs-linux from archzfs, no DKMS), pool
# rpool imported, module loaded. [cachyos] has the EAC ZFS module and its
# zfs-utils pin matches. Normal user.
# Expected: ready with changes; setup installs linux-cachyos-eac-zfs.
scenario() {
    fx_zfs_desktop zfs rpool/ROOT/arch
    fx_dir /sys/module/zfs
    fx_file /dev/zfs ""
    printf 'rpool\n' | fx_cmd 0 zpool list -H -o name
    fx_zfs_pacman_q zfs-linux 2.4.1_6.18.1.arch1.1-1 zfs-utils 2.4.1-1
    fx_eac_zfs_repo 2.4.1
}
