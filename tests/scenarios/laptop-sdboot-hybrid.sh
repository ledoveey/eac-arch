# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Laptop: systemd-boot, ESP at /boot (root-only), no encryption, Intel iGPU
# + NVIDIA Ampere laptop GPU with precompiled nvidia-open, firmware already in
# Setup Mode, SHA-256 PCR bank off, Arch has a newer nvidia-utils than the
# EAC pin, stale "Fallback Linux Boot Manager" entry. Normal user.
# Expected: ready with changes.
scenario() {
    fx_arch_os
    fx_uefi
    fx_dmi "Example Computers Inc." 10
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 0
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 1
    fx_efivar_utf16 LoaderInfo "$FX_LOADER" "systemd-boot 262.2-1-arch"
    fx_tpm2 no
    fx_cpu GenuineIntel
    fx_pci 0000:00:02.0 0x030000 0x8086 0x9a49
    fx_pci 0000:01:00.0 0x030200 0x10de 0x25a2
    fx_file /proc/cmdline "root=UUID=$FX_ZERO_UUID rw quiet"
    fx_file /etc/mkinitcpio.conf 'HOOKS=(base systemd autodetect microcode modconf keyboard sd-vconsole block filesystems fsck)'
    fx_file /etc/mkinitcpio.d/linux.preset 'PRESETS=(default)
default_uki="/boot/EFI/Linux/arch-linux.efi"'
    fx_pacman_conf
    fx_unreadable /boot

    printf '6.18.1-arch1-1\n' | fx_cmd 0 uname -r
    printf '/boot\n' | fx_cmd 0 bootctl --print-esp-path
    printf '/boot\n' | fx_cmd 0 bootctl --print-boot-path
    printf '/ btrfs /dev/nvme0n1p2\n/boot vfat /dev/nvme0n1p1\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
    printf 'Mounted on Avail Size\n/ 100000000000 500000000000\n/boot 300000000 1073741824\n' | fx_cmd 0 df -l -B1 --output=target,avail,size
    {
        printf 'BootCurrent: 0001\nBootOrder: 0001,0003\n'
        printf 'Boot0001* Linux Boot Manager\tHD(1,GPT,%s,0x800,0x200000)/\\EFI\\systemd\\systemd-bootx64.efi\n' "$FX_ZERO_UUID"
        printf 'Boot0003* Fallback Linux Boot Manager\tHD(1,GPT,%s,0x800,0x200000)/\\EFI\\systemd\\systemd-boot-fallbackx64.efi\n' "$FX_ZERO_UUID"
    } | fx_cmd 0 efibootmgr
    fx_cmd 0 lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS <<'OUT'
NAME="/dev/nvme0n1" TYPE="disk" FSTYPE="" MOUNTPOINTS=""
NAME="/dev/nvme0n1p1" TYPE="part" FSTYPE="vfat" MOUNTPOINTS="/boot"
NAME="/dev/nvme0n1p2" TYPE="part" FSTYPE="btrfs" MOUNTPOINTS="/\x0a/home"
OUT
    fx_cmd 0 pacman -Q <<'OUT'
linux 6.18.1.arch1-1
mkinitcpio 41-1
nvidia-open 620.90.01-1
nvidia-utils 620.90.01-1
systemd 262.2-1
OUT
    printf '' | fx_cmd 0 pacman -Qqm
    fx_syncdb core systemd 262.2-1
    fx_syncdb extra nvidia-utils 620.90.01-1
    fx_cachyos_repo 620.85.02 262.2-1
}
