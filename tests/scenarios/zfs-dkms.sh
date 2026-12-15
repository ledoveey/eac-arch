# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ZFS through DKMS: zfs-dkms + zfs-utils, data pool only (root on ext4), the
# module is loaded. [cachyos] has the EAC ZFS module. Normal user.
# Expected: ready with changes; setup installs linux-cachyos-eac-zfs.
scenario() {
    fx_zfs_desktop ext4 /dev/nvme0n1p3
    fx_file /proc/cmdline "root=UUID=$FX_ZERO_UUID rw"
    fx_dir /var/lib/dkms/zfs/2.4.1/6.18.1-arch1-1/x86_64
    fx_file /proc/modules 'zfs 6602752 6 - Live 0x0000000000000000 (POE)
spl 155648 1 zfs, Live 0x0000000000000000 (OE)'
    fx_zfs_pacman_q dkms 3.4.5-1 zfs-dkms 2.4.1-1 zfs-utils 2.4.1-1
    fx_eac_zfs_repo 2.4.1
}
