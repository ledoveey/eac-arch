# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ZFS seen only through an imported pool: no zfs* package (module built by
# hand), no /sys/module entry, root on ext4. [cachyos] has no EAC ZFS module.
# Normal user.
# Expected: unsupported (setup must not install the EAC kernel without it).
scenario() {
    fx_zfs_desktop ext4 /dev/nvme0n1p3
    fx_file /proc/cmdline "root=UUID=$FX_ZERO_UUID rw"
    fx_file /dev/zfs ""
    printf 'tank\n' | fx_cmd 0 zpool list -H -o name
    fx_zfs_pacman_q
}
