# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Several unsupported things at once: a VM, no TPM, shim, a separate /boot
# partition with the ESP at /efi, a LUKS keyfile in FILES=(), a CachyOS
# optimized repository, a locally built EAC kernel. Expected: unsupported.
scenario() {
    fx_arch_os
    printf 'kvm\n' | fx_cmd 0 systemd-detect-virt
    fx_uefi
    fx_dmi "Example Virtual Inc." 1
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 0
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
    fx_efivar_blob db "$FX_SECURITY" "Microsoft Corporation UEFI CA 2011"
    fx_cpu AuthenticAMD
    fx_file /proc/cmdline "cryptdevice=UUID=$FX_ZERO_UUID:root cryptkey=rootfs:/crypto_keyfile.bin root=/dev/mapper/root"
    fx_file /etc/mkinitcpio.conf 'FILES=(/crypto_keyfile.bin)
HOOKS=(base udev autodetect modconf block encrypt filesystems)'
    fx_pacman_conf cachyos-v3 cachyos
    fx_sparse /boot/vmlinuz-linux 15M
    fx_sparse /boot/initramfs-linux.img 60M

    printf '6.18.1-arch1-1\n' | fx_cmd 0 uname -r
    printf '/efi\n' | fx_cmd 0 bootctl --print-esp-path
    printf '/efi\n' | fx_cmd 0 bootctl --print-boot-path
    printf '/ ext4 /dev/mapper/root\n/boot ext4 /dev/vda2\n/efi vfat /dev/vda1\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
    printf 'Mounted on Avail Size\n/ 20000000000 40000000000\n/efi 200000000 268435456\n' | fx_cmd 0 df -l -B1 --output=target,avail,size
    printf 'BootCurrent: 0004\nBoot0004* Arch Linux (shim)\tHD(1,GPT,%s,0x800,0x80000)/\\EFI\\arch\\shimx64.efi\n' "$FX_ZERO_UUID" | fx_cmd 0 efibootmgr
    fx_cmd 0 lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS <<'OUT'
NAME="/dev/vda1" TYPE="part" FSTYPE="vfat" MOUNTPOINTS="/efi"
NAME="/dev/vda2" TYPE="part" FSTYPE="ext4" MOUNTPOINTS="/boot"
NAME="/dev/vda3" TYPE="part" FSTYPE="crypto_LUKS" MOUNTPOINTS=""
NAME="/dev/mapper/root" TYPE="crypt" FSTYPE="ext4" MOUNTPOINTS="/"
OUT
    fx_cmd 0 pacman -Q <<'OUT'
linux 6.18.1.arch1-1
linux-cachyos-eac 7.3.7-1
mkinitcpio 41-1
systemd 262.2-1
OUT
    printf 'linux-cachyos-eac\n' | fx_cmd 0 pacman -Qqm
    printf 'Name            : linux-cachyos-eac\nPackager        : Unknown Packager\nValidated By    : None\n' | fx_cmd 0 pacman -Qi linux-cachyos-eac
}
