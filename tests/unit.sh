#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Unit tests for pure helper functions. No root, no network.
set -euo pipefail

root=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
EAC_ARCH_LIB="$root/lib"
# shellcheck source=../lib/common.sh
. "$root/lib/common.sh"
# shellcheck source=../lib/findings.sh
. "$root/lib/findings.sh"
# shellcheck source=../lib/syncdb.sh
. "$root/lib/syncdb.sh"
# shellcheck source=../lib/quirks.sh
. "$root/lib/quirks.sh"
# shellcheck source=../lib/detect/gpu.sh
. "$root/lib/detect/gpu.sh"
# shellcheck source=../lib/detect/boot.sh
. "$root/lib/detect/boot.sh"
# shellcheck source=../lib/detect/packages.sh
. "$root/lib/detect/packages.sh"
# shellcheck source=../lib/pkgs.sh
. "$root/lib/pkgs.sh"
# shellcheck source=../lib/detect/modules.sh
. "$root/lib/detect/modules.sh"
# shellcheck source=lib/fixture.sh
. "$root/tests/lib/fixture.sh"
# shellcheck source=../lib/actions.sh
. "$root/lib/actions.sh"
# shellcheck source=../lib/setup/esp.sh
. "$root/lib/setup/esp.sh"
# shellcheck source=../lib/setup/pacman.sh
. "$root/lib/setup/pacman.sh"
# shellcheck source=../lib/setup/bootloader.sh
. "$root/lib/setup/bootloader.sh"

pass=0
fail=0

t() {
    # t <description> <cmd...>: expect success
    if "${@:2}"; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s\n' "$1"
        fail=$((fail + 1))
    fi
}

f() {
    # f <description> <cmd...>: expect failure
    if "${@:2}"; then
        printf 'FAIL (expected false): %s\n' "$1"
        fail=$((fail + 1))
    else
        pass=$((pass + 1))
    fi
}

eq() {
    # eq <description> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s: expected [%s], got [%s]\n' "$1" "$2" "$3"
        fail=$((fail + 1))
    fi
}

# pin_matches
t "pin without pkgrel matches any pkgrel" pin_matches 620.85.02 620.85.02-1
t "pin without pkgrel ignores epoch" pin_matches 620.85.02 1:620.85.02-3
f "pin without pkgrel, newer version" pin_matches 620.85.02 620.90.01-1
t "pin with pkgrel exact" pin_matches 262.2-1 262.2-1
f "pin with pkgrel, other pkgrel" pin_matches 262.2-1 262.2-2
f "pin with pkgrel, other version" pin_matches 262.2-1 262.3-1

# nvidia_generation
eq "RTX 3060 Ti (GA104)" turing+ "$(nvidia_generation 0x2489)"
eq "RTX 2080 (TU104)" turing+ "$(nvidia_generation 0x1e82)"
eq "GTX 1650 (TU117)" turing+ "$(nvidia_generation 0x1f82)"
eq "GTX 1080 (GP104)" maxwell-volta "$(nvidia_generation 0x1b80)"
eq "GTX 970 (GM204)" maxwell-volta "$(nvidia_generation 0x13c2)"
eq "GTX 780 (GK110)" old "$(nvidia_generation 0x1004)"

# config parsers (text only, never sourced)
cfg=$(mktemp)
trap 'rm -f "$cfg"' EXIT
printf '%s\n' '# HOOKS=(commented)' 'MODULES=(nvidia nvidia_drm)' 'FILES=()' \
    'HOOKS=(base udev  # inline comment' '  autodetect "kms"' '  block)' \
    'default_uki="/boot/EFI/Linux/x.efi"  # comment' '#default_image="/boot/old.img"' \
    'touch /should-never-run' > "$cfg"
eq "multi-line array with comments and quotes" "base udev autodetect kms block" "$(conf_array "$cfg" HOOKS)"
eq "empty array" "" "$(conf_array "$cfg" FILES)"
f "unassigned array" conf_array "$cfg" NOPE
eq "scalar with quotes and comment" "/boot/EFI/Linux/x.efi" "$(conf_scalar "$cfg" default_uki)"
f "commented-out scalar" conf_scalar "$cfg" default_image

# offline mode never touches the network: a fake curl records any call
shim=$(mktemp -d)
printf '#!/bin/sh\ntouch "%s/called"\nexit 1\n' "$shim" > "$shim/curl"
chmod 755 "$shim/curl"
sync_with_fake_curl() (
    # Runs in a subshell, so PATH and the syncdb state do not leak.
    PATH="$shim:$PATH"
    EAC_ARCH_FIXTURES=""
    SYNCDB_OFFLINE=$1
    syncdb_load cachyos
    syncdb_cleanup
)
sync_with_fake_curl 1
f "offline: curl not called" test -e "$shim/called"
sync_with_fake_curl 0
t "online: curl is called (shim sanity check)" test -e "$shim/called"
rm -rf "$shim"

# fixture names
eq "fixture name" "df_-l_-B1_--output=target,avail,size" "$(_fixture_name df -l -B1 --output=target,avail,size)"
eq "fixture name with path" "systemd-cryptenroll_-dev-nvme0n1p2" "$(_fixture_name systemd-cryptenroll /dev/nvme0n1p2)"

# quirks
t "ASUS board vendor" quirks_find "ASUSTeK COMPUTER INC."
eq "ASUS quirk file" asus.conf "$(basename "$QUIRK_FILE")"
eq "ASUS: no firmware-builtin" no "$(quirk_get enroll_firmware_builtin)"
t "Gigabyte" quirks_find "Gigabyte Technology Co., Ltd."
t "MSI" quirks_find "Micro-Star International Co., Ltd."
t "Lenovo" quirks_find "LENOVO"
eq "Lenovo: firmware steps" 2 "$(quirk_get firmware | wc -l)"
f "unknown vendor" quirks_find "Example Computers Inc."
f "empty vendor" quirks_find ""

# findings and verdict
FINDINGS=()
EAC_ARCH_STATE=""
add_finding ok a x "fine"
eq "verdict ready" ready "$(verdict)"
add_finding change a y "will change"
eq "verdict changes" changes "$(verdict)"
eq "rc changes" 10 "$(verdict_rc)"
EAC_ARCH_STATE=set-up
eq "verdict set-up wins over change" set-up "$(verdict)"
add_finding blocker a z "stop"
eq "verdict blocker wins" unsupported "$(verdict)"
eq "rc unsupported" 20 "$(verdict_rc)"
t "has_finding" has_finding y
f "has_finding missing" has_finding nope

# consent: shown like a blocker, but setup is not refused
FINDINGS=()
EAC_ARCH_STATE=""
add_finding change gpu nvidia.dkms "replaced"
add_finding consent gpu nvidia.kernels-without-nvidia "These kernels lose their NVIDIA driver: linux-zen"
eq "consent: verdict stays changes" changes "$(verdict)"
eq "consent: rc stays 10" 10 "$(verdict_rc)"
eq "consent: tag" "[ASK!]" "$(EAC_ARCH_COLOR=0 _level_tag consent)"
t "consent: human report points at it" grep -q 'setup stops for your consent before changing anything' <<< "$(EAC_ARCH_COLOR=0 render_human gpu)"
eq "consent: porcelain level" "consent	gpu	nvidia.kernels-without-nvidia" "$(render_porcelain | grep kernels-without)"

# is_interactive: the test seam wins over the terminal check
t "interactive: seam 1" env EAC_ARCH_INTERACTIVE=1 bash -c ". '$root/lib/common.sh'; is_interactive" < /dev/null
f "interactive: seam 0" env EAC_ARCH_INTERACTIVE=0 bash -c ". '$root/lib/common.sh'; is_interactive"
f "interactive: no terminal" env -u EAC_ARCH_INTERACTIVE bash -c ". '$root/lib/common.sh'; is_interactive" < /dev/null

# setup: kernel command line
eq "base cmdline drops BOOT_IMAGE, initrd and EAC options" "root=/dev/sda2 rw quiet" \
    "$(base_cmdline "BOOT_IMAGE=/vmlinuz-linux root=/dev/sda2 initrd=/amd-ucode.img rw lockdown=none quiet module.sig_enforce=0")"
eq "eac cmdline appends the EAC options once" \
    "root=/dev/sda2 rw lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1" \
    "$(eac_cmdline "$(eac_cmdline "root=/dev/sda2 rw")")"
eq "cmdline with a glob character" "root=/dev/sda2 x=*" "$(base_cmdline "root=/dev/sda2 x=*")"
t "root= found" cmdline_has_root "quiet root=UUID=x rw"
f "no root=" cmdline_has_root "quiet rootflags=subvol=@ rw"

# setup: fstab
fst=$'# /boot/efi comment\nUUID=A /     ext4 rw 0 1\nUUID=B\t/efi\tvfat\trw,umask=0077\t0 2'
eq "fstab: one ESP entry" 1 "$(fstab_esp_lines "$fst" /efi)"
eq "fstab: commented entry ignored" 0 "$(fstab_esp_lines "$fst" /boot/efi)"
eq "fstab: only the mount point changes" $'# /boot/efi comment\nUUID=A /     ext4 rw 0 1\nUUID=B\t/boot\tvfat\trw,umask=0077\t0 2' \
    "$(fstab_move "$fst" /efi /boot)"

# setup: pacman configs
pc=$'#\n[options]\nArchitecture = auto\nIgnorePkg = foo\n\n[core]\nInclude = /etc/pacman.d/mirrorlist'
once=$(pacman_system_conf "$pc")
eq "system pacman.conf: block is added once" "$once" "$(pacman_system_conf "$once")"
eq "system pacman.conf: strip restores the original" "$pc" "$(pacman_strip_block "$once")"
eac=$(pacman_eac_conf "$once" "yay linux-cachyos-eac paru")
t "eac pacman.conf: AUR packages ignored, EAC packages not" grep -qx 'IgnorePkg = yay paru' <<< "$eac"
f "eac pacman.conf: no EAC IgnorePkg block" grep -q 'eac-arch: begin' <<< "$eac"
eq "eac pacman.conf: [cachyos] is the last repository" "[cachyos]" "$(grep '^\[' <<< "$eac" | tail -n1)"
f "pacman.conf without [options]" pacman_system_conf $'[core]\nInclude = x'
t "system pacman.conf: every EAC module is in IgnorePkg" grep -qx 'IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx linux-cachyos-eac-zfs linux-cachyos-eac-r8125 systemd-boot-cachyos-signed cachyos-eac-signing-key' <<< "$once"
old_block=$'#\n[options]\n# eac-arch: begin (EAC packages come from [cachyos] via eac-arch update)\nIgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx systemd-boot-cachyos-signed cachyos-eac-signing-key\n# eac-arch: end\nArchitecture = auto\nIgnorePkg = foo\n\n[core]\nInclude = /etc/pacman.d/mirrorlist'
eq "system pacman.conf: an old block is replaced by the current one" "$once" "$(pacman_system_conf "$old_block")"
unterminated=$'#\n[options]\n# eac-arch: begin (EAC packages come from [cachyos] via eac-arch update)\nIgnorePkg = linux-cachyos-eac\nArchitecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist'
strip_quiet() { pacman_strip_block "$1" >/dev/null; }
f "pacman.conf: a block without its end marker is not stripped" strip_quiet "$unterminated"
f "system pacman.conf: a block without its end marker is refused" pacman_system_conf "$unterminated"
f "eac pacman.conf: a block without its end marker is refused" pacman_eac_conf "$unterminated" ""

# packages recorded as installed from [cachyos]: upgraded by the eac-arch
# config (not ignored), kept from AUR helpers by the system IgnorePkg
CACHYOS_RECORDED="nvidia-580xx-utils opencl-nvidia-580xx"
eac=$(pacman_eac_conf "$once" "yay nvidia-580xx-utils paru opencl-nvidia-580xx")
t "record: recorded packages are not ignored by the eac-arch config" grep -qx 'IgnorePkg = yay paru' <<< "$eac"
t "record: system IgnorePkg lists them after the EAC packages" grep -qx 'IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx linux-cachyos-eac-zfs linux-cachyos-eac-r8125 systemd-boot-cachyos-signed cachyos-eac-signing-key nvidia-580xx-utils opencl-nvidia-580xx' <<< "$(pacman_system_conf "$pc")"
CACHYOS_RECORDED=""
rec_root=$(mktemp -d)
record_load_probe() (
    EAC_ARCH_SYSROOT=$rec_root
    mkdir -p "$rec_root/var/lib/eac-arch"
    printf '# comment\nnvidia-580xx-utils\n\nbad name\n../x\nlib32-nvidia-580xx-utils # trailing\n' > "$rec_root$EAC_CACHYOS_RECORD"
    cachyos_record_load
    printf '%s|%s' "$CACHYOS_RECORD_PRESENT" "$CACHYOS_RECORDED"
)
eq "record: comments, blanks and invalid names skipped" "1|nvidia-580xx-utils lib32-nvidia-580xx-utils" "$(record_load_probe)"
record_missing_probe() (
    EAC_ARCH_SYSROOT=$rec_root/none
    cachyos_record_load
    printf '%s|%s' "$CACHYOS_RECORD_PRESENT" "$CACHYOS_RECORDED"
)
eq "record: missing" "0|" "$(record_missing_probe)"
rm -rf "$rec_root"
origin_probe() (
    # origin_probe <validated by> <packager> <expected packager>
    fx_init "$(mktemp -d)"
    EAC_ARCH_FIXTURES=$FX_CMD
    fx_qi nvidia-580xx-utils "$1" "$2"
    if pkg_repo_signed_by nvidia-580xx-utils "$3"; then echo yes; else echo no; fi
)
eq "origin: signed [cachyos] build" yes "$(origin_probe Signature "$FX_CACHYOS_PACKAGER" "$FX_CACHYOS_PACKAGER")"
eq "origin: local build (AUR)" no "$(origin_probe None "$FX_CACHYOS_PACKAGER" "$FX_CACHYOS_PACKAGER")"
eq "origin: other packager" no "$(origin_probe Signature "Someone <x@example.org>" "$FX_CACHYOS_PACKAGER")"
eq "origin: unknown [cachyos] packager" no "$(origin_probe Signature "$FX_CACHYOS_PACKAGER" "")"

# actions: dry-run writes nothing, a real write is journaled with a backup.
# set -e does not apply inside a function called from `if`, so every check
# returns explicitly.
act_root=$(mktemp -d)
actions_dry_run() (
    EAC_ARCH_SYSROOT=$act_root
    EAC_ARCH_STATE_DIR=/state
    mkdir -p "$act_root/etc"
    printf 'old\n' > "$act_root/etc/x"
    EAC_ARCH_DRY_RUN=1
    act_begin test
    printf 'new\n' | act_write /etc/x 644 >/dev/null || return 1
    act_run - false >/dev/null || return 1
    [ "$(cat "$act_root/etc/x")" = old ] || return 1
    [ ! -e "$act_root/state" ] || return 1
)
actions_real() (
    EAC_ARCH_SYSROOT=$act_root
    EAC_ARCH_STATE_DIR=/state
    EAC_ARCH_CMD_LOG=$act_root/cmds
    EAC_ARCH_DRY_RUN=0
    act_begin test
    printf 'new\n' | act_write /etc/x 644 || return 1
    printf 'newer\n' | act_write /etc/x 644 || return 1
    act_run "undo it" touch it || return 1
    [ "$(cat "$act_root/etc/x")" = newer ] || return 1
    [ "$(cat "$act_root$ACT_BACKUP_DIR/etc/x")" = old ] || return 1
    [ "$(cat "$act_root$ACT_BACKUP_DIR/etc/x.2")" = new ] || return 1
    grep -qP '\ttest\twrite\t/etc/x\t\S+/etc/x$' "$act_root/state/journal" || return 1
    grep -qP '\ttest\trun\tundo\\ it\ttouch\tit$' "$act_root/state/journal" || return 1
    [ "$(cat "$act_root/cmds")" = "touch it" ] || return 1
)
t "actions: dry-run changes nothing" actions_dry_run
t "actions: journal and backups" actions_real
rm -rf "$act_root"

# actions: files below /sys are read, not copied with cp (efivarfs rejects
# cp's lseek); a failed copy is reported.
save_root=$(mktemp -d)
sys_backup_without_cp() (
    EAC_ARCH_SYSROOT=$save_root
    ACT_BACKUP_DIR=/bk
    mkdir -p "$save_root/sys/firmware/efi/efivars" "$save_root/etc"
    printf 'abcd' > "$save_root/sys/firmware/efi/efivars/db-x"
    printf 'x' > "$save_root/etc/y"
    cp() { return 1; }
    [ "$(_act_save /sys/firmware/efi/efivars/db-x)" = /bk/sys/firmware/efi/efivars/db-x ] || return 1
    [ "$(cat "$save_root/bk/sys/firmware/efi/efivars/db-x")" = abcd ] || return 1
    if _act_save /etc/y >/dev/null; then return 1; fi
)
t "actions: /sys files saved without cp, cp failures reported" sys_backup_without_cp
rm -rf "$save_root"

# syncdb: a newer database extracted after an older one replaces it
db_root=$(mktemp -d)
syncdb_reextract() (
    mkdir -p "$db_root/a/pkg-1-1" "$db_root/b/pkg-2-1"
    printf '%%NAME%%\npkg\n\n%%VERSION%%\n1-1\n' > "$db_root/a/pkg-1-1/desc"
    printf '%%NAME%%\npkg\n\n%%VERSION%%\n2-1\n' > "$db_root/b/pkg-2-1/desc"
    (cd "$db_root/a" && bsdtar -czf "$db_root/old.db" pkg-1-1)
    (cd "$db_root/b" && bsdtar -czf "$db_root/new.db" pkg-2-1)
    SYNCDB_TMP=$db_root/tmp
    _syncdb_extract extra "$db_root/old.db" || return 1
    _syncdb_extract extra "$db_root/new.db" || return 1
    [ "$(syncdb_version extra pkg)" = 2-1 ] || return 1
)
t "syncdb: re-extracting replaces the old database" syncdb_reextract
rm -rf "$db_root"

# ZFS detection: each signal on its own, and none. Runs detect_zfs in a
# subshell against a fixture machine and prints what it found.
zfs_probe() {
    # zfs_probe <fixture function>: "<in use>|<root>|<signals>"
    local dir
    dir=$(mktemp -d)
    (
        fx_init "$dir"
        printf '/ ext4 /dev/sda2\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
        printf 'linux 6.18.1.arch1-1\n' | fx_cmd 0 pacman -Q
        "$1"
    )
    (
        EAC_ARCH_SYSROOT=$dir/root
        EAC_ARCH_FIXTURES=$dir/cmd
        PKGS_LOADED=0
        PKG_VERSION=()
        MOUNTS=""
        pkgs_load
        detect_zfs
        printf '%s|%s|%s' "$ZFS_IN_USE" "$ZFS_ROOT" "$ZFS_SIGNALS"
    ) 2>&1
    rm -rf "$dir"
}
zfs_none() { :; }
zfs_dkms() {
    printf 'linux 6.18.1.arch1-1\nzfs-dkms 2.4.1-1\nzfs-utils 2.4.1-1\n' | fx_cmd 0 pacman -Q
    fx_dir /var/lib/dkms/zfs/2.4.1
}
zfs_prebuilt() {
    printf 'linux-lts 6.12.60-1\nzfs-linux-lts 2.4.1_6.12.60.1-1\nzfs-utils 2.4.1-1\n' | fx_cmd 0 pacman -Q
}
zfs_lsmod() {
    fx_file /proc/modules 'zfs 6602752 6 - Live 0x0000000000000000 (POE)'
}
zfs_sysmodule() {
    fx_dir /sys/module/zfs
}
zfs_pool() {
    fx_file /dev/zfs ""
    printf 'tank\nbackup\n' | fx_cmd 0 zpool list -H -o name
}
zfs_pool_nodev() {
    # zpool installed, /dev/zfs missing: zpool is never run (it could load
    # the module); no fixture exists, so running it would print an error.
    :
}
zfs_pool_missing_cmd() {
    fx_file /dev/zfs ""
    fx_missing_cmd zpool
}
zfs_pool_fails() {
    fx_file /dev/zfs ""
    printf 'no pools available\n' | fx_cmd 1 zpool list -H -o name
}
zfs_pool_none() {
    fx_file /dev/zfs ""
    printf 'no pools available\n' | fx_cmd 0 zpool list -H -o name
}
zfs_root() {
    printf '/ zfs rpool/ROOT/arch\n/boot vfat /dev/sda1\n' | fx_cmd 0 findmnt -rn -o TARGET,FSTYPE,SOURCE
}
zfs_no_mounts() {
    printf '' | fx_cmd 1 findmnt -rn -o TARGET,FSTYPE,SOURCE
}
eq "zfs: none" "0|0|" "$(zfs_probe zfs_none)"
eq "zfs: dkms" "1|0|packages: zfs-dkms zfs-utils; DKMS module zfs" "$(zfs_probe zfs_dkms)"
eq "zfs: prebuilt zfs-linux-lts" "1|0|packages: zfs-linux-lts zfs-utils" "$(zfs_probe zfs_prebuilt)"
eq "zfs: module in /proc/modules" "1|0|zfs kernel module loaded" "$(zfs_probe zfs_lsmod)"
eq "zfs: module in /sys/module" "1|0|zfs kernel module loaded" "$(zfs_probe zfs_sysmodule)"
eq "zfs: pools only" "1|0|imported pools: tank backup" "$(zfs_probe zfs_pool)"
eq "zfs: zpool not run without /dev/zfs" "0|0|" "$(zfs_probe zfs_pool_nodev)"
eq "zfs: zpool not installed" "0|0|" "$(zfs_probe zfs_pool_missing_cmd)"
eq "zfs: zpool fails" "0|0|" "$(zfs_probe zfs_pool_fails)"
eq "zfs: zpool reports no pools" "0|0|" "$(zfs_probe zfs_pool_none)"
eq "zfs: root on ZFS" "1|1|root file system on ZFS (rpool/ROOT/arch)" "$(zfs_probe zfs_root)"
eq "zfs: no mount table" "0|0|" "$(zfs_probe zfs_no_mounts)"

# setup: the ZFS module is planned whenever ZFS is in use
zfs_plan() {
    # zfs_plan <in use>: SETUP_PACKAGES
    ZFS_IN_USE=$1 GPU_EAC_MODULE="" GPU_NVIDIA_GEN=""
    setup_package_list
    printf '%s' "${SETUP_PACKAGES[*]}"
}
eq "plan: ZFS in use" "linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-zfs" "$(zfs_plan 1)"
eq "plan: no ZFS" "linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools" "$(zfs_plan 0)"

# r8125 detection: each signal on its own, and none. The in-kernel r8169
# driving an RTL8125 is never a signal, only reported.
r8125_probe() {
    # r8125_probe <fixture function>: "<in use>|<r8169>|<signals>"
    local dir
    dir=$(mktemp -d)
    (
        fx_init "$dir"
        printf 'linux 6.18.1.arch1-1\n' | fx_cmd 0 pacman -Q
        "$1"
    )
    (
        EAC_ARCH_SYSROOT=$dir/root
        EAC_ARCH_FIXTURES=$dir/cmd
        PKGS_LOADED=0
        PKG_VERSION=()
        pkgs_load
        detect_r8125
        printf '%s|%s|%s' "$R8125_IN_USE" "$R8125_R8169" "$R8125_SIGNALS"
    ) 2>&1
    rm -rf "$dir"
}
r8125_none() { :; }
r8125_dkms() {
    printf 'dkms 3.4.5-1\nlinux 6.18.1.arch1-1\nr8125-dkms 9.016.01-1\n' | fx_cmd 0 pacman -Q
    fx_dir /var/lib/dkms/r8125/9.016.01
}
r8125_pkg() {
    printf 'linux 6.18.1.arch1-1\nr8125 9.016.01-1\n' | fx_cmd 0 pacman -Q
}
r8125_prebuilt() {
    printf 'linux-lts 6.12.60-1\nlinux-lts-r8125 9.016.01_6.12.60-1\n' | fx_cmd 0 pacman -Q
}
r8125_eac_only() {
    # The EAC module alone is what setup installed, not a sign of use.
    printf 'linux 6.18.1.arch1-1\nlinux-cachyos-eac-r8125 7.3.7-3\n' | fx_cmd 0 pacman -Q
}
r8125_dkms_tree() {
    fx_dir /var/lib/dkms/r8125/9.016.01
}
r8125_lsmod() {
    fx_file /proc/modules 'r8125 1028096 0 - Live 0x0000000000000000 (OE)'
}
r8125_sysmodule() {
    fx_dir /sys/module/r8125
}
r8125_lookalike() {
    # Other packages and modules whose names merely contain r8125/r8169.
    printf 'linux 6.18.1.arch1-1\nlinux-r8125-notes 1-1\nxr8125 1-1\n' | fx_cmd 0 pacman -Q
    fx_file /proc/modules 'r8169 106496 0 - Live 0x0000000000000000'
}
r8125_by_r8169() {
    fx_pci 0000:05:00.0 0x020000 0x10ec 0x8125
    mkdir -p "$FX_ROOT/sys/bus/pci/drivers/r8169"
    ln -s ../../../bus/pci/drivers/r8169 "$FX_ROOT/sys/bus/pci/devices/0000:05:00.0/driver"
}
r8125_by_r8169_lsmod() {
    fx_pci 0000:05:00.0 0x020000 0x10ec 0x3000
    fx_file /proc/modules 'r8169 106496 0 - Live 0x0000000000000000'
}
r8125_nic_no_driver() {
    fx_pci 0000:05:00.0 0x020000 0x10ec 0x8125
}
r8125_and_r8169() {
    # r8125 in use wins; the r8169 note is only for machines without it.
    r8125_by_r8169
    fx_dir /sys/module/r8125
}
r8125_no_files() {
    printf '' | fx_cmd 1 pacman -Q
}
eq "r8125: none" "0|0|" "$(r8125_probe r8125_none)"
eq "r8125: dkms" "1|0|packages: r8125-dkms; DKMS module r8125" "$(r8125_probe r8125_dkms)"
eq "r8125: package r8125" "1|0|packages: r8125" "$(r8125_probe r8125_pkg)"
eq "r8125: prebuilt linux-lts-r8125" "1|0|packages: linux-lts-r8125" "$(r8125_probe r8125_prebuilt)"
eq "r8125: EAC module alone" "0|0|" "$(r8125_probe r8125_eac_only)"
eq "r8125: DKMS tree only" "1|0|DKMS module r8125" "$(r8125_probe r8125_dkms_tree)"
eq "r8125: module in /proc/modules" "1|0|r8125 kernel module loaded" "$(r8125_probe r8125_lsmod)"
eq "r8125: module in /sys/module" "1|0|r8125 kernel module loaded" "$(r8125_probe r8125_sysmodule)"
eq "r8125: lookalike names" "0|0|" "$(r8125_probe r8125_lookalike)"
eq "r8125: RTL8125 bound to r8169" "0|1|" "$(r8125_probe r8125_by_r8169)"
eq "r8125: RTL8125, r8169 loaded" "0|1|" "$(r8125_probe r8125_by_r8169_lsmod)"
eq "r8125: RTL8125 without a driver" "0|0|" "$(r8125_probe r8125_nic_no_driver)"
eq "r8125: r8125 and r8169" "1|0|r8125 kernel module loaded" "$(r8125_probe r8125_and_r8169)"
eq "r8125: no package list" "0|0|" "$(r8125_probe r8125_no_files)"

# setup: the r8125 module is planned whenever r8125 is in use
r8125_plan() {
    # r8125_plan <r8125 in use> <zfs in use>: SETUP_PACKAGES
    R8125_IN_USE=$1 ZFS_IN_USE=$2 GPU_EAC_MODULE="" GPU_NVIDIA_GEN=""
    setup_package_list
    printf '%s' "${SETUP_PACKAGES[*]}"
}
eq "plan: r8125 in use" "linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-r8125" "$(r8125_plan 1 0)"
eq "plan: r8125 and ZFS" "linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-zfs linux-cachyos-eac-r8125" "$(r8125_plan 1 1)"
eq "plan: no r8125" "linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools" "$(r8125_plan 0 0)"

# setup: the EAC module for the GPU generation is planned
gpu_plan() {
    # gpu_plan <GPU_EAC_MODULE> <GPU_NVIDIA_GEN>: SETUP_PACKAGES
    R8125_IN_USE=0 ZFS_IN_USE=0 GPU_EAC_MODULE=$1 GPU_NVIDIA_GEN=$2
    setup_package_list
    printf '%s' "${SETUP_PACKAGES[*]}"
}
eq "plan: Maxwell to Volta" "linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx" "$(gpu_plan "$NVIDIA_580XX_EAC_MODULE" maxwell-volta)"

# Maxwell to Volta: current-branch packages that conflict with the 580xx module
legacy_current() {
    # legacy_current <pacman -Q names...>
    local n
    PKG_VERSION=()
    for n in "$@"; do PKG_VERSION[$n]=1; done
    nvidia_current_on_legacy
}
eq "legacy current: nvidia-dkms + nvidia-utils" "nvidia-utils nvidia-dkms" "$(legacy_current nvidia-dkms nvidia-utils)"
eq "legacy current: 580xx only" "" "$(legacy_current nvidia-580xx-dkms nvidia-580xx-utils opencl-nvidia)"
eq "legacy current: opencl without 580xx utils" "opencl-nvidia lib32-opencl-nvidia" "$(legacy_current opencl-nvidia lib32-opencl-nvidia)"
eq "legacy current: open modules" "nvidia-utils lib32-nvidia-utils nvidia-open" "$(legacy_current nvidia-open nvidia-utils lib32-nvidia-utils)"
PKG_VERSION=()

# nvidia_plan: the NVIDIA part that setup and update share
nv_plan() {
    # nv_plan <GPU_EAC_MODULE> <GPU_NVIDIA_GEN> <pacman -Q names...>: "packages|replaced"
    local n
    GPU_EAC_MODULE=$1 GPU_NVIDIA_GEN=$2
    shift 2
    PKG_VERSION=()
    for n in "$@"; do PKG_VERSION[$n]=1; done
    nvidia_plan
    printf '%s|%s' "${NV_PACKAGES[*]}" "${NV_REPLACED[*]}"
}
eq "nvidia plan: Turing, nvidia-open-dkms, linux" "nvidia-open|nvidia-open-dkms" "$(nv_plan "$NVIDIA_OPEN_EAC_MODULE" turing+ linux nvidia-open-dkms nvidia-utils)"
eq "nvidia plan: Turing, module in place" "|" "$(nv_plan "$NVIDIA_OPEN_EAC_MODULE" turing+ linux nvidia-open nvidia-utils linux-cachyos-eac-nvidia-open)"
eq "nvidia plan: Turing, 580xx" "nvidia-utils nvidia-open-lts|nvidia-580xx-dkms nvidia-580xx-utils" "$(nv_plan "$NVIDIA_OPEN_EAC_MODULE" turing+ linux-lts nvidia-580xx-dkms nvidia-580xx-utils)"
eq "nvidia plan: Pascal, 580xx dkms" "|nvidia-580xx-dkms" "$(nv_plan "$NVIDIA_580XX_EAC_MODULE" maxwell-volta linux nvidia-580xx-dkms nvidia-580xx-utils)"
PKG_VERSION=()
GPU_EAC_MODULE="" GPU_NVIDIA_GEN=""

# setup_keep_userspace: kept NVIDIA user space installed as a dependency
keep_probe() (
    # keep_probe <deps> <replaced> <installed...>
    local n deps=$1 replaced=$2
    shift 2
    fx_init "$(mktemp -d)"
    EAC_ARCH_FIXTURES=$FX_CMD
    printf '%s' "$deps" | tr ' ' '\n' | fx_cmd 0 pacman -Qqd
    PKG_VERSION=()
    for n in "$@"; do PKG_VERSION[$n]=1; done
    read -r -a SETUP_REPLACED <<< "$replaced"
    setup_keep_userspace
)
eq "keep: 580xx utils as a dependency" "nvidia-580xx-utils lib32-nvidia-580xx-utils" "$(keep_probe "nvidia-580xx-utils lib32-nvidia-580xx-utils dkms" nvidia-580xx-dkms nvidia-580xx-dkms nvidia-580xx-utils lib32-nvidia-580xx-utils dkms)"
eq "keep: explicitly installed" "" "$(keep_probe "dkms" nvidia-580xx-dkms nvidia-580xx-dkms nvidia-580xx-utils)"
eq "keep: replaced user space is not kept" "" "$(keep_probe "nvidia-580xx-utils" "nvidia-580xx-dkms nvidia-580xx-utils" nvidia-580xx-dkms nvidia-580xx-utils)"
eq "keep: current nvidia-utils" "nvidia-utils" "$(keep_probe "nvidia-utils" nvidia-open-dkms nvidia-open-dkms nvidia-utils)"

# pacman_repo_enabled
repo_probe() (
    # repo_probe <pacman.conf text> <repo>
    local r
    r=$(mktemp -d)
    EAC_ARCH_SYSROOT=$r
    mkdir -p "$r/etc"
    printf '%s\n' "$1" > "$r/etc/pacman.conf"
    if pacman_repo_enabled "$2"; then echo yes; else echo no; fi
    rm -rf "$r"
)
eq "multilib enabled" yes "$(repo_probe $'[options]\n[multilib]\nInclude = x' multilib)"
eq "multilib commented out" no "$(repo_probe $'[options]\n#[multilib]\n#Include = x' multilib)"
eq "multilib with a comment" yes "$(repo_probe $'[options]\n  [multilib] # 32-bit\nInclude = x' multilib)"
eq "multilib-testing is not multilib" no "$(repo_probe $'[options]\n[multilib-testing]\nInclude = x' multilib)"
eq "unreadable pacman.conf: no blocker" yes "$(EAC_ARCH_SYSROOT=/nonexistent pacman_repo_enabled multilib && echo yes || echo no)"

printf 'unit: %d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
    exit 1
fi
