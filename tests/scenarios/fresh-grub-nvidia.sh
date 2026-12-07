# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Desktop on plain Arch: GRUB, ESP at /boot/efi, LUKS root, NVIDIA Ampere
# with nvidia-open-dkms, VirtualBox DKMS, Secure Boot off with factory keys,
# ASUS board, AMD CPU. Run as a normal user. Expected: ready with changes.
scenario() {
    fx_arch_os
    fx_uefi
    fx_dmi "ASUSTeK COMPUTER INC." 3 "American Megatrends Inc."
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 0
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
    fx_efivar_blob db "$FX_SECURITY" "Microsoft Corporation UEFI CA 2011 / Microsoft Windows Production PCA 2011"
    fx_efivar_blob dbx "$FX_SECURITY" "example revoked hashes"
    fx_tpm2 yes
    fx_cpu AuthenticAMD
    fx_iommu 4
    fx_pci 0000:01:00.0 0x030000 0x10de 0x2489
    fx_file /proc/cmdline "BOOT_IMAGE=/vmlinuz-linux cryptdevice=PARTUUID=$FX_ZERO_UUID:root root=/dev/mapper/root rw"
    fx_file /etc/mkinitcpio.conf 'MODULES=(nvidia nvidia_modeset nvidia_uvm nvidia_drm)
FILES=()
HOOKS=(base udev autodetect microcode modconf kms keyboard keymap consolefont block encrypt filesystems fsck)'
    fx_file /etc/mkinitcpio.d/linux.preset 'ALL_kver="/boot/vmlinuz-linux"
PRESETS=(default)
default_image="/boot/initramfs-linux.img"'
    fx_file /etc/default/grub 'GRUB_TIMEOUT=5'
    fx_pacman_conf
    fx_sparse /boot/vmlinuz-linux 15M
    fx_sparse /boot/initramfs-linux.img 130M
    fx_sparse /boot/amd-ucode.img 100K
    fx_unreadable /boot/efi

    printf '6.18.1-arch1-1\n' | fx_cmd 0 uname -r
    printf '/boot/efi\n' | fx_cmd 0 bootctl --print-esp-path
    printf '/boot/efi\n' | fx_cmd 0 bootctl --print-boot-path
    printf '/ ext4 /dev/mapper/root\n/boot/efi vfat /dev/nvme0n1p1\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
    printf 'Mounted on Avail Size\n/ 50000000000 900000000000\n/boot/efi 500000000 1073741824\n' | fx_cmd 0 df -l -B1 --output=target,avail,size
    printf 'BootCurrent: 0002\nBootOrder: 0002\nBoot0002* GRUB\tHD(1,GPT,%s,0x800,0x200000)/\\EFI\\GRUB\\grubx64.efi\n' "$FX_ZERO_UUID" | fx_cmd 0 efibootmgr
    fx_cmd 0 lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS <<'OUT'
NAME="/dev/nvme0n1" TYPE="disk" FSTYPE="" MOUNTPOINTS=""
NAME="/dev/nvme0n1p1" TYPE="part" FSTYPE="vfat" MOUNTPOINTS="/boot/efi"
NAME="/dev/nvme0n1p2" TYPE="part" FSTYPE="crypto_LUKS" MOUNTPOINTS=""
NAME="/dev/mapper/root" TYPE="crypt" FSTYPE="ext4" MOUNTPOINTS="/"
OUT
    fx_cmd 0 pacman -Q <<'OUT'
dkms 3.4.5-1
grub 2:2.14-1
linux 6.18.1.arch1-1
linux-headers 6.18.1.arch1-1
mkinitcpio 41-1
nvidia-open-dkms 620.80.01-1
nvidia-utils 620.80.01-1
paru 2.1.0-1
systemd 262.1-1
virtualbox-host-dkms 7.2.22-1
yay 13.1.0-1
OUT
    printf 'paru\nyay\n' | fx_cmd 0 pacman -Qqm
    fx_dir /var/lib/dkms/nvidia/620.80.01/6.18.1-arch1-1/x86_64
    fx_dir /var/lib/dkms/vboxhost/7.2.22_OSE/6.18.1-arch1-1/x86_64
    fx_syncdb core systemd 262.2-1
    fx_syncdb extra nvidia-utils 620.85.02-1
    fx_cachyos_repo 620.85.02 262.2-1
}
