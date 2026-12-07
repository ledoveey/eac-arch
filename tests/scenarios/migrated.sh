# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# A machine where the migration is finished: Secure Boot on with own +
# Microsoft keys + CachyOS EAC CA, CachyOS-signed systemd-boot, EAC packages,
# nvidia-open-lts, VirtualBox DKMS, empty dbx. Gigabyte board. Run as root.
# Expected: already set up (with warnings).
scenario() {
    FX_UID=0
    fx_arch_os
    fx_uefi
    fx_dmi "Gigabyte Technology Co., Ltd." 3 "American Megatrends International, LLC."
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 1
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
    fx_efivar_blob db "$FX_SECURITY" "Database Key / Microsoft UEFI CA 2023 / CachyOS EAC CA"
    fx_efivar_utf16 LoaderInfo "$FX_LOADER" "systemd-boot 262.2-1-arch"
    fx_tpm2 yes
    fx_cpu AuthenticAMD
    fx_iommu 8
    fx_pci 0000:01:00.0 0x030000 0x10de 0x2489
    fx_file /proc/cmdline "cryptdevice=PARTUUID=$FX_ZERO_UUID:root root=/dev/mapper/root rw"
    fx_file /etc/mkinitcpio.conf 'MODULES=(nvidia nvidia_modeset nvidia_uvm nvidia_drm)
HOOKS=(base udev autodetect microcode modconf keyboard keymap consolefont block encrypt filesystems fsck)'
    fx_file /etc/mkinitcpio.d/linux-lts.preset 'PRESETS=(default)
default_uki="/boot/EFI/Linux/arch-linux-lts.efi"'
    fx_pacman_conf
    fx_file /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed "placeholder systemd-boot signed by the CachyOS EAC CA"
    fx_file /boot/EFI/systemd/systemd-bootx64.efi "placeholder systemd-boot signed by the CachyOS EAC CA"
    fx_file /boot/loader/entries/cachyos-eac.conf "title CachyOS (EAC)"
    fx_sparse /boot/EFI/Linux/arch-linux-lts.efi 125M
    fx_sparse /boot/initramfs-linux-cachyos-eac.img 110M

    printf '6.18.66-1-lts\n' | fx_cmd 0 uname -r
    printf '/boot\n' | fx_cmd 0 bootctl --print-esp-path
    printf '/boot\n' | fx_cmd 0 bootctl --print-boot-path
    printf '/ ext4 /dev/mapper/root\n/boot vfat /dev/nvme0n1p1\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
    printf 'Mounted on Avail Size\n/ 70000000000 900000000000\n/boot 500000000 838860800\n' | fx_cmd 0 df -l -B1 --output=target,avail,size
    printf 'BootCurrent: 0001\nBootOrder: 0001\nBoot0001* Linux Boot Manager\tHD(1,GPT,%s,0x800,0x200000)/\\EFI\\systemd\\systemd-bootx64.efi\n' "$FX_ZERO_UUID" | fx_cmd 0 efibootmgr
    fx_cmd 0 lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS <<'OUT'
NAME="/dev/nvme0n1p1" TYPE="part" FSTYPE="vfat" MOUNTPOINTS="/boot"
NAME="/dev/nvme0n1p2" TYPE="part" FSTYPE="crypto_LUKS" MOUNTPOINTS=""
NAME="/dev/mapper/root" TYPE="crypt" FSTYPE="ext4" MOUNTPOINTS="/"
OUT
    printf 'LUKS header information\nVersion:       \t2\n\nKeyslots:\n  0: luks2\nTokens:\nDigests:\n' | fx_cmd 0 cryptsetup luksDump /dev/nvme0n1p2
    fx_cmd 0 pacman -Q <<'OUT'
cachyos-eac-signing-key 1-2
dkms 3.4.5-1
linux-cachyos-eac 7.3.7-3
linux-cachyos-eac-nvidia-open 7.3.7-3
linux-lts 6.18.66-1
mkinitcpio 41-1
nvidia-open-lts 1:620.85.02-1
nvidia-utils 620.85.02-1
systemd 262.2-1
systemd-boot-cachyos-signed 262.2_1-1
virtualbox-host-dkms 7.2.22-1
yay 13.1.0-1
OUT
    printf 'cachyos-eac-signing-key\nlinux-cachyos-eac\nlinux-cachyos-eac-nvidia-open\nsystemd-boot-cachyos-signed\nyay\n' | fx_cmd 0 pacman -Qqm
    printf 'Name            : linux-cachyos-eac\nPackager        : Unknown Packager\nValidated By    : Signature\n' | fx_cmd 0 pacman -Qi linux-cachyos-eac
    fx_dir /var/lib/dkms/vboxhost/7.2.22_OSE/6.18.66-1-lts/x86_64
    fx_file /var/lib/dkms/mok.pub "placeholder, not a directory"
    fx_syncdb core systemd 262.2-1
    fx_syncdb extra nvidia-utils 620.85.02-1
    fx_cachyos_repo 620.85.02 262.2-1
}
