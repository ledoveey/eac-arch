# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Helpers to build synthetic test machines. A scenario script calls these to
# fill $FX_ROOT (system files, used as EAC_ARCH_SYSROOT) and $FX_CMD (command
# output, used as EAC_ARCH_FIXTURES). All data must be obviously fake:
# zero UUIDs, example vendors, made-up package lists.

FX_GLOBAL=8be4df61-93ca-11d2-aa0d-00e098032b8c
FX_SECURITY=d719b2cb-3d3a-4596-a3bc-dad00e67656f
FX_LOADER=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
FX_ZERO_UUID=00000000-0000-0000-0000-000000000000

fx_init() {
    # fx_init <dir>
    FX_ROOT=$1/root
    FX_CMD=$1/cmd
    mkdir -p "$FX_ROOT" "$FX_CMD"
    FX_UID=1000
}

fx_file() {
    # fx_file </path> [content]: content from the argument or stdin.
    local f="$FX_ROOT$1"
    mkdir -p "$(dirname "$f")"
    if [ $# -ge 2 ]; then
        printf '%s\n' "$2" > "$f"
    else
        cat > "$f"
    fi
}

fx_sparse() {
    # fx_sparse </path> <size, e.g. 120M>: a sparse file of that size.
    local f="$FX_ROOT$1"
    mkdir -p "$(dirname "$f")"
    truncate -s "$2" "$f"
}

fx_dir() {
    mkdir -p "$FX_ROOT$1"
}

_fx_efivar_file() {
    printf '%s/sys/firmware/efi/efivars/%s-%s' "$FX_ROOT" "$1" "$2"
}

fx_efivar_u8() {
    # fx_efivar_u8 <name> <guid> <0-255>
    local f
    f=$(_fx_efivar_file "$1" "$2")
    mkdir -p "$(dirname "$f")"
    # shellcheck disable=SC2059
    printf "\\006\\000\\000\\000\\$(printf '%03o' "$3")" > "$f"
}

fx_efivar_blob() {
    # fx_efivar_blob <name> <guid> <ascii text>: stands in for a signature
    # list; check only looks for certificate subject names in it.
    local f
    f=$(_fx_efivar_file "$1" "$2")
    mkdir -p "$(dirname "$f")"
    { printf '\047\000\000\000'; printf '%s' "$3"; } > "$f"
}

fx_efivar_utf16() {
    # fx_efivar_utf16 <name> <guid> <ascii string>
    local f
    f=$(_fx_efivar_file "$1" "$2")
    mkdir -p "$(dirname "$f")"
    { printf '\006\000\000\000'; printf '%s' "$3" | iconv -f ASCII -t UTF-16LE; printf '\000\000'; } > "$f"
}

fx_cmd() {
    # fx_cmd <rc> <cmd> [args...] < output: command output from stdin.
    local rc=$1 base
    shift
    base="$FX_CMD/$(_fixture_name "$@")"
    cat > "$base.out"
    if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$rc" > "$base.rc"
    fi
}

fx_missing_cmd() {
    printf '%s\n' "$1" >> "$FX_CMD/missing-commands"
}

fx_unreadable() {
    # fx_unreadable </path>: root-only for a non-root run.
    printf '%s\n' "$1" >> "$FX_CMD/unreadable"
}

fx_pci() {
    # fx_pci <slot> <class> <vendor> <device>
    local d="$FX_ROOT/sys/bus/pci/devices/$1"
    mkdir -p "$d"
    printf '%s\n' "$2" > "$d/class"
    printf '%s\n' "$3" > "$d/vendor"
    printf '%s\n' "$4" > "$d/device"
}

fx_syncdb() {
    # fx_syncdb <repo> <name> <version> [depends...]
    local repo=$1 name=$2 ver=$3 d
    shift 3
    d="$FX_CMD/syncdb/$repo/$name-$ver"
    mkdir -p "$d"
    {
        printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "$name" "$ver"
        if [ $# -gt 0 ]; then
            printf '%%DEPENDS%%\n'
            printf '%s\n' "$@"
            printf '\n'
        fi
    } > "$d/desc"
}

fx_syncdb_field() {
    # fx_syncdb_field <repo> <name> <version> <FIELD> <value>: adds a field
    # to a package written by fx_syncdb.
    printf '%%%s%%\n%s\n\n' "$4" "$5" >> "$FX_CMD/syncdb/$1/$2-$3/desc"
}

FX_CACHYOS_PACKAGER="CachyOS <admin@cachyos.example>"

fx_qi() {
    # fx_qi <pkg> <validated by> [packager]: what `pacman -Qi <pkg>` reports.
    printf 'Name            : %s\nPackager        : %s\nValidated By    : %s\n' "$1" "${3:-Unknown Packager}" "$2" \
        | fx_cmd 0 pacman -Qi "$1"
}

# --- Common building blocks ---------------------------------------------

fx_arch_os() {
    fx_file /etc/os-release 'NAME="Arch Linux"
ID=arch'
    printf 'x86_64\n' | fx_cmd 0 uname -m
    printf 'none\n' | fx_cmd 1 systemd-detect-virt
    # The desktop user (game fixes live in their home).
    printf 'user\n' | fx_cmd 0 id -un
    printf 'user:x:1000:1000::/home/user:/bin/bash\n' | fx_cmd 0 getent passwd user
    fx_dir /home/user
}

fx_uefi() {
    fx_file /sys/firmware/efi/fw_platform_size 64
}

fx_dmi() {
    # fx_dmi <board vendor> <chassis type> [bios vendor]
    fx_file /sys/class/dmi/id/board_vendor "$1"
    fx_file /sys/class/dmi/id/sys_vendor "$1"
    fx_file /sys/class/dmi/id/board_name "EXAMPLE-BOARD"
    fx_file /sys/class/dmi/id/bios_vendor "${3:-Example Firmware Inc.}"
    fx_file /sys/class/dmi/id/chassis_type "$2"
}

fx_tpm2() {
    # fx_tpm2 [sha256=yes]
    fx_file /sys/class/tpm/tpm0/tpm_version_major 2
    if [ "${1:-yes}" = yes ]; then
        fx_file /sys/class/tpm/tpm0/pcr-sha256/0 "0000"
    fi
}

fx_cpu() {
    fx_file /proc/cpuinfo "vendor_id	: $1"
}

fx_iommu() {
    # fx_iommu <groups> [type]
    local i
    for i in $(seq 0 $(($1 - 1))); do
        fx_file "/sys/kernel/iommu_groups/$i/type" "${2:-DMA}"
    done
}

# Scenario files pass the extra sections; shellcheck sees only this file.
# shellcheck disable=SC2120
fx_pacman_conf() {
    # fx_pacman_conf [extra section...]
    {
        printf '[options]\nArchitecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n'
        printf '[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n'
        for s in "$@"; do
            printf '\n[%s]\nInclude = /etc/pacman.d/cachyos-mirrorlist\n' "$s"
        done
    } | fx_file /etc/pacman.conf
}

fx_cachyos_repo() {
    # fx_cachyos_repo <nvidia-utils pin> <systemd pin>
    fx_syncdb cachyos linux-cachyos-eac 7.3.7-3
    fx_syncdb cachyos linux-cachyos-eac-nvidia-open 7.3.7-3 "linux-cachyos-eac=7.3.7-3" "nvidia-utils=$1"
    fx_syncdb cachyos systemd-boot-cachyos-signed 262.2_1-1 "systemd=$2"
    fx_syncdb cachyos cachyos-eac-signing-key 1-2
    fx_syncdb cachyos yay 13.1.0-1
    fx_syncdb cachyos paru 2.1.0-1
}

# --- ZFS -----------------------------------------------------------------

fx_zfs_desktop() {
    # fx_zfs_desktop <root fstype> <root source>: AMD desktop, AMD GPU,
    # systemd-boot with the ESP at /boot, firmware in Setup Mode, pins
    # matching. The ZFS scenarios add their own signals on top.
    fx_arch_os
    fx_uefi
    fx_dmi "Example Computers Inc." 3
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 0
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 1
    fx_efivar_utf16 LoaderInfo "$FX_LOADER" "systemd-boot 262.2-1-arch"
    fx_tpm2 yes
    fx_cpu AuthenticAMD
    fx_iommu 8
    fx_pci 0000:03:00.0 0x030000 0x1002 0x73bf
    fx_file /proc/cmdline "root=ZFS=$2 rw"
    fx_file /etc/mkinitcpio.conf 'HOOKS=(base udev autodetect microcode modconf keyboard keymap block zfs filesystems)'
    fx_file /etc/mkinitcpio.d/linux.preset 'PRESETS=(default)
default_image="/boot/initramfs-linux.img"'
    # shellcheck disable=SC2119
    fx_pacman_conf
    fx_sparse /boot/initramfs-linux.img 40M

    printf '6.18.1-arch1-1\n' | fx_cmd 0 uname -r
    printf '/boot\n' | fx_cmd 0 bootctl --print-esp-path
    printf '/boot\n' | fx_cmd 0 bootctl --print-boot-path
    printf '/ %s %s\n/boot vfat /dev/nvme0n1p1\n' "$1" "$2" | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
    printf 'Mounted on Avail Size\n/ 100000000000 500000000000\n/boot 800000000 1073741824\n' | fx_cmd 0 df -l -B1 --output=target,avail,size
    printf 'BootCurrent: 0001\nBootOrder: 0001\nBoot0001* Linux Boot Manager\tHD(1,GPT,%s,0x800,0x200000)/\\EFI\\systemd\\systemd-bootx64.efi\n' "$FX_ZERO_UUID" | fx_cmd 0 efibootmgr
    fx_cmd 0 lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS <<'OUT'
NAME="/dev/nvme0n1" TYPE="disk" FSTYPE="" MOUNTPOINTS=""
NAME="/dev/nvme0n1p1" TYPE="part" FSTYPE="vfat" MOUNTPOINTS="/boot"
NAME="/dev/nvme0n1p2" TYPE="part" FSTYPE="zfs_member" MOUNTPOINTS=""
OUT
    printf '' | fx_cmd 0 pacman -Qqm
    fx_syncdb core systemd 262.2-1
    fx_syncdb extra mesa 1:26.0.1-1
    fx_cachyos_repo 620.85.02 262.2-1
}

fx_zfs_pacman_q() {
    # fx_zfs_pacman_q [package version]...: base packages plus the given ones.
    {
        printf 'linux 6.18.1.arch1-1\nmkinitcpio 41-1\nsystemd 262.2-1\n'
        while [ $# -ge 2 ]; do
            printf '%s %s\n' "$1" "$2"
            shift 2
        done
    } | sort | fx_cmd 0 pacman -Q
}

fx_eac_zfs_repo() {
    # fx_eac_zfs_repo <zfs-utils pin>: [cachyos] provides the EAC ZFS module.
    fx_syncdb cachyos linux-cachyos-eac-zfs 7.3.7-3 "linux-cachyos-eac=7.3.7-3" "zfs-utils=$1"
}

# --- r8125 ---------------------------------------------------------------

fx_ext4_desktop() {
    # fx_ext4_desktop: the ZFS desktop without ZFS (root on ext4).
    fx_zfs_desktop ext4 /dev/nvme0n1p3
    fx_file /proc/cmdline "root=UUID=$FX_ZERO_UUID rw"
    fx_file /etc/mkinitcpio.conf 'HOOKS=(base udev autodetect microcode modconf keyboard keymap block filesystems)'
    fx_cmd 0 lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS <<'OUT'
NAME="/dev/nvme0n1" TYPE="disk" FSTYPE="" MOUNTPOINTS=""
NAME="/dev/nvme0n1p1" TYPE="part" FSTYPE="vfat" MOUNTPOINTS="/boot"
NAME="/dev/nvme0n1p3" TYPE="part" FSTYPE="ext4" MOUNTPOINTS="/"
OUT
}

fx_r8125_desktop() {
    # fx_r8125_desktop: the ext4 desktop with a Realtek RTL8125 on the PCI
    # bus. The r8125 scenarios add their signals.
    fx_ext4_desktop
    fx_pci 0000:05:00.0 0x020000 0x10ec 0x8125
}

fx_eac_r8125_repo() {
    # [cachyos] provides the EAC r8125 module.
    fx_syncdb cachyos linux-cachyos-eac-r8125 7.3.7-3 "linux-cachyos-eac=7.3.7-3"
}

# --- NVIDIA 580xx (Maxwell to Volta) -------------------------------------

fx_nvidia_580xx_desktop() {
    # fx_nvidia_580xx_desktop: the ext4 desktop with a Pascal GPU (GTX 1080,
    # 10de:1b80) instead of the AMD one, driven by nvidia-580xx-dkms and
    # nvidia-580xx-utils from the AUR (not in the Arch repositories).
    fx_ext4_desktop
    rm -rf "$FX_ROOT/sys/bus/pci/devices/0000:03:00.0"
    fx_pci 0000:01:00.0 0x030000 0x10de 0x1b80
    printf 'nvidia-580xx-dkms\nnvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
}

fx_nvidia_580xx_pacman_q() {
    # fx_nvidia_580xx_pacman_q <installed nvidia-580xx-utils version> [package version]...
    local utils=$1
    shift
    fx_zfs_pacman_q dkms 3.4.5-1 nvidia-580xx-dkms "$utils" nvidia-580xx-utils "$utils" "$@"
}

fx_eac_nvidia_580xx_repo() {
    # fx_eac_nvidia_580xx_repo <nvidia-580xx-utils pin>: [cachyos] provides
    # the EAC 580xx module.
    fx_syncdb cachyos linux-cachyos-eac-nvidia-580xx 7.3.7-3 "linux-cachyos-eac=7.3.7-3" "nvidia-580xx-utils=$1" libglvnd
}

fx_nvidia_turing_desktop() {
    # fx_nvidia_turing_desktop: the 580xx desktop with a Turing GPU (RTX 2070,
    # 10de:1f02) instead of the Pascal one; [extra] has the nvidia-utils that
    # linux-cachyos-eac-nvidia-open pins.
    fx_nvidia_580xx_desktop
    rm -rf "$FX_ROOT/sys/bus/pci/devices/0000:01:00.0"
    fx_pci 0000:01:00.0 0x030000 0x10de 0x1f02
    fx_syncdb extra nvidia-utils 620.85.02-1
}
