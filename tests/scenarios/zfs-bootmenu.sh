# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Root on ZFS booted by ZFSBootMenu in portable mode: the ESP is not mounted,
# bootctl finds no ESP, zpool is not installed, no zfs* package is known to
# pacman. Only the root mount shows ZFS. Normal user.
# Expected: unsupported, with a clear note on what eac-arch can do here.
scenario() {
    fx_zfs_desktop zfs zroot/ROOT/default
    rm -f "$FX_CMD"/bootctl_*
    printf '' | fx_cmd 1 bootctl --print-esp-path
    printf '' | fx_cmd 1 bootctl --print-boot-path
    rm -f "$FX_ROOT/sys/firmware/efi/efivars/LoaderInfo-$FX_LOADER"
    printf '/ zfs zroot/ROOT/default\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
    printf 'Mounted on Avail Size\n/ 100000000000 500000000000\n' | fx_cmd 0 df -l -B1 --output=target,avail,size
    printf 'BootCurrent: 0002\nBootOrder: 0002\nBoot0002* ZFSBootMenu\tHD(1,GPT,%s,0x800,0x200000)/\\EFI\\ZBM\\VMLINUZ.EFI\n' "$FX_ZERO_UUID" | fx_cmd 0 efibootmgr
    fx_missing_cmd zpool
    rm -f "$FX_ROOT/boot/initramfs-linux.img"
    fx_zfs_pacman_q
    fx_eac_zfs_repo 2.4.1
}
