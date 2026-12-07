#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Tests for `eac-arch setup` phase 1 on synthetic machines. Files are written
# into a fake root (EAC_ARCH_SYSROOT); commands that would change the system
# (pacman, bootctl, mount, ...) are only recorded in a command log
# (EAC_ARCH_CMD_LOG), never run. No root, no network, no real system data.
set -euo pipefail

root=$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")
bin="$root/bin/eac-arch"
# shellcheck source=../lib/common.sh
. "$root/lib/common.sh"
# shellcheck source=lib/fixture.sh
. "$root/tests/lib/fixture.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -n "${KEEP_TMP:-}" ]; then trap - EXIT; printf "tmp: %s\n" "$tmp"; fi
pass=0
fail=0
SIGNED=/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed
CA=/usr/share/cachyos-eac/cachyos-eac-ca.crt
KEY=882DCFE48E2051D48E2562ABF3B607488DB35A47

check_true() {
    # check_true <description> <cmd...>
    if "${@:2}"; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s\n' "$1"
        fail=$((fail + 1))
    fi
}

check_eq() {
    # check_eq <description> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        printf 'FAIL: %s\n  expected: [%s]\n  got:      [%s]\n' "$1" "$2" "$3"
        fail=$((fail + 1))
    fi
}

load_scenario() {
    # load_scenario <name>: defines scenario() from tests/scenarios/<name>.sh
    unset -f scenario
    # shellcheck source=/dev/null
    . "$root/tests/scenarios/$1.sh"
}

as_root_machine() {
    # Extras every setup machine needs: root, readable ESP, fstab, the files
    # pacman would install (pacman itself only goes to the command log),
    # signature checks and the CachyOS key lookup.
    FX_UID=0
    rm -f "$FX_CMD/unreadable"
    fx_file "$SIGNED" "placeholder systemd-boot signed by the CachyOS EAC CA"
    fx_file "$CA" "placeholder certificate"
    fx_sparse /boot/vmlinuz-linux-cachyos-eac 16M
    fx_sparse /boot/initramfs-linux-cachyos-eac.img 64M
    printf 'Signature verification OK\n' | fx_cmd 0 sbverify --cert "$CA" /boot/vmlinuz-linux-cachyos-eac
    printf 'Signature verification OK\n' | fx_cmd 0 sbverify --cert "$CA" /boot/EFI/systemd/systemd-bootx64.efi
    printf 'gpg: error reading key: No public key\n' | fx_cmd 2 pacman-key --list-keys "$KEY"
}

build() {
    # build <dir> <scenario> [extra function]
    local dir=$1
    (
        load_scenario "$2"
        fx_init "$dir"
        scenario
        as_root_machine
        if [ -n "${3:-}" ]; then
            "$3"
        fi
        printf '%s\n' "$FX_UID" > "$dir/uid"
    )
}

run_setup() {
    # run_setup <dir> <stdin text> [args...]: output in <dir>/log, rc printed.
    local dir=$1 input=$2 rc=0
    shift 2
    printf '%s\n' "$input" | EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" \
        EAC_ARCH_UID="$(cat "$dir/uid")" EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 \
        "$bin" "$@" setup > "$dir/log" 2>&1 || rc=$?
    printf '%s' "$rc"
}

snapshot() {
    # snapshot <dir>: every path, mode and file content below the fake root.
    (cd "$1/root" && find . -printf '%p %m\n' | sort && find . -type f -exec sha256sum {} + | sort)
}

show_log_on_fail() {
    if [ "$fail" -ne "$1" ]; then
        sed 's/^/      | /' "$2/log"
    fi
}

# Machines with a matching nvidia-utils pin.
fresh_grub_root() {
    printf 'UUID=%s / ext4 rw 0 1\nUUID=0000-0000 /boot/efi vfat rw,umask=0077 0 2\n' "$FX_ZERO_UUID" | fx_file /etc/fstab
    printf 'LUKS header information\nVersion:       \t2\n\nKeyslots:\n  0: luks2\nTokens:\nDigests:\n' \
        | fx_cmd 0 cryptsetup luksDump /dev/nvme0n1p2
    fx_dir /boot/efi/EFI/GRUB
    # What bootctl install (command log only) would leave on the ESP.
    fx_file /boot/EFI/systemd/systemd-bootx64.efi "placeholder systemd-boot signed by the CachyOS EAC CA"
}
laptop_pins_match() {
    rm -rf "$FX_CMD/syncdb/extra"
    fx_syncdb extra nvidia-utils 620.85.02-1
    printf 'UUID=%s / btrfs rw 0 0\nUUID=0000-0000 /boot vfat rw,umask=0077 0 2\n' "$FX_ZERO_UUID" | fx_file /etc/fstab
}

# --- 1. GRUB, ESP at /boot/efi: full phase 1 ------------------------------
d="$tmp/grub"
before=$fail
build "$d" fresh-grub-nvidia fresh_grub_root
rc=$(run_setup "$d" setup)
check_eq "grub: rc" 0 "$rc"
r="$d/root"
check_eq "grub: EAC entry" "title   CachyOS (EAC)
linux   /vmlinuz-linux-cachyos-eac
initrd  /initramfs-linux-cachyos-eac.img
options cryptdevice=PARTUUID=$FX_ZERO_UUID:root root=/dev/mapper/root rw lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1" \
    "$(cat "$r/boot/loader/entries/cachyos-eac.conf" 2>/dev/null)"
check_eq "grub: normal entry (microcode hook: no ucode initrd)" "title   Arch Linux (linux)
linux   /vmlinuz-linux
initrd  /initramfs-linux.img
options cryptdevice=PARTUUID=$FX_ZERO_UUID:root root=/dev/mapper/root rw" \
    "$(cat "$r/boot/loader/entries/arch-linux.conf" 2>/dev/null)"
check_eq "grub: loader.conf defaults to the normal kernel" "default arch-linux.conf
timeout 3
editor  no" "$(cat "$r/boot/loader/loader.conf" 2>/dev/null)"
check_eq "grub: fstab moved to /boot" "UUID=$FX_ZERO_UUID / ext4 rw 0 1
UUID=0000-0000 /boot vfat rw,umask=0077 0 2" "$(cat "$r/etc/fstab")"
check_eq "grub: commands, in order" "pacman-key --recv-keys $KEY --keyserver hkps://keyserver.ubuntu.com
pacman-key --lsign-key $KEY
pacman --config /etc/eac-arch/pacman.conf -Sy
umount /boot/efi
systemctl daemon-reload
mount /boot
pacman --config /etc/eac-arch/pacman.conf -Su --needed linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open nvidia-open
bootctl install" "$(cat "$d/commands" 2>/dev/null)"
check_true "grub: system pacman.conf has the IgnorePkg block" \
    grep -qx 'IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx systemd-boot-cachyos-signed cachyos-eac-signing-key' "$r/etc/pacman.conf"
check_true "grub: system pacman.conf has no [cachyos]" test -z "$(grep -x '\[cachyos\]' "$r/etc/pacman.conf" || true)"
check_eq "grub: eac pacman.conf ends with [cachyos]" "[cachyos]
Include = /etc/eac-arch/cachyos-mirrorlist" "$(tail -n2 "$r/etc/eac-arch/pacman.conf")"
check_true "grub: eac pacman.conf ignores AUR packages" grep -qx 'IgnorePkg = paru yay' "$r/etc/eac-arch/pacman.conf"
check_true "grub: eac pacman.conf has no EAC IgnorePkg" test -z "$(grep 'linux-cachyos-eac-nvidia-580xx' "$r/etc/eac-arch/pacman.conf" || true)"
check_eq "grub: state" "phase=1-done" "$(cat "$r/var/lib/eac-arch/state" 2>/dev/null)"
check_true "grub: fstab backed up" test -n "$(find "$r/var/lib/eac-arch/backup" -path '*/etc/fstab' -print -quit)"
check_true "grub: /boot backed up" test -n "$(find "$r/var/lib/eac-arch/backup" -path '*/boot/vmlinuz-linux' -print -quit)"
check_true "grub: Secure Boot variables backed up" test -n "$(find "$r/var/lib/eac-arch/backup" -name "db-$FX_SECURITY" -print -quit)"
j="$r/var/lib/eac-arch/journal"
check_true "grub: journal records the fstab write" grep -qP '\twrite\t/etc/fstab\t/var/lib/eac-arch/backup/phase1-[0-9TZ]+/etc/fstab(\.[0-9]+)?$' "$j"
check_true "grub: journal records undo for the mount" grep -qP '\trun\tmount\\ /boot/efi\tumount\t/boot/efi$' "$j"
check_true "grub: journal records the entry as new" grep -qP '\twrite\t/boot/loader/entries/cachyos-eac.conf\t-$' "$j"
check_true "grub: firmware steps for ASUS" grep -q 'Clear Secure Boot Keys' "$r/var/lib/eac-arch/firmware-steps.txt"
check_true "grub: no Secure Boot key command" test -z "$(grep -E 'sbctl (create|enroll)' "$d/commands" || true)"
show_log_on_fail "$before" "$d"

# Running again: phase 2 is not implemented.
rc=$(run_setup "$d" setup)
check_eq "grub: second run says phase 2 is not implemented" 3 "$rc"

# --- 2. Dry run changes nothing -------------------------------------------
d="$tmp/dry"
before=$fail
build "$d" fresh-grub-nvidia fresh_grub_root
snapshot "$d" > "$tmp/dry.before"
rc=$(run_setup "$d" "" --dry-run)
check_eq "dry-run: rc" 0 "$rc"
snapshot "$d" > "$tmp/dry.after"
check_true "dry-run: fake root unchanged" cmp -s "$tmp/dry.before" "$tmp/dry.after"
check_true "dry-run: no command run" test ! -e "$d/commands"
check_true "dry-run: shows the EAC entry" grep -q 'create /boot/loader/entries/cachyos-eac.conf' "$d/log"
check_true "dry-run: shows the fstab change" grep -q '^    +UUID=0000-0000 /boot vfat' "$d/log"
check_true "dry-run: shows bootctl install" grep -q '\[dry-run\] bootctl install' "$d/log"
show_log_on_fail "$before" "$d"

# --- 3. Declined: nothing changes -----------------------------------------
d="$tmp/declined"
build "$d" fresh-grub-nvidia fresh_grub_root
snapshot "$d" > "$tmp/declined.before"
rc=$(run_setup "$d" "yes")
check_eq "declined: rc" 4 "$rc"
snapshot "$d" > "$tmp/declined.after"
check_true "declined: fake root unchanged" cmp -s "$tmp/declined.before" "$tmp/declined.after"
check_true "declined: no command run" test ! -e "$d/commands"

# --- 4. systemd-boot at /boot, UKI, pins match ----------------------------
d="$tmp/sdboot"
before=$fail
build "$d" laptop-sdboot-hybrid laptop_pins_match
rc=$(run_setup "$d" setup)
check_eq "sdboot: rc" 0 "$rc"
r="$d/root"
check_true "sdboot: signed systemd-boot copied to the ESP" cmp -s "$r$SIGNED" "$r/boot/EFI/systemd/systemd-bootx64.efi"
check_true "sdboot: no bootctl install" test -z "$(grep bootctl "$d/commands" || true)"
check_true "sdboot: no mount change" test -z "$(grep -E '^(u?mount) ' "$d/commands" || true)"
check_true "sdboot: no extra entry for the UKI kernel" test ! -e "$r/boot/loader/entries/arch-linux.conf"
check_eq "sdboot: loader.conf defaults to the UKI" "default arch-linux.efi
timeout 3
editor  no" "$(cat "$r/boot/loader/loader.conf" 2>/dev/null)"
check_true "sdboot: options without EAC duplicates" grep -qx "options root=UUID=$FX_ZERO_UUID rw quiet lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1" "$r/boot/loader/entries/cachyos-eac.conf"
check_true "sdboot: generic firmware steps" grep -q 'generic' "$r/var/lib/eac-arch/firmware-steps.txt"
check_true "sdboot: Setup Mode step" grep -q 'already cleared' "$r/var/lib/eac-arch/firmware-steps.txt"
check_true "sdboot: SHA-256 bank step" grep -q 'SHA-256 PCR bank' "$r/var/lib/eac-arch/firmware-steps.txt"
show_log_on_fail "$before" "$d"

# --- 5. Version pin mismatch: stops before the ESP and packages -----------
d="$tmp/pins"
before=$fail
build "$d" laptop-sdboot-hybrid
printf 'UUID=0000-0000 /boot vfat rw 0 2\n' > "$d/root/etc/fstab"
rc=$(run_setup "$d" setup)
check_eq "pins: rc" 21 "$rc"
check_true "pins: no package transaction" test -z "$(grep -e '-Su' "$d/commands" || true)"
check_true "pins: no boot entry" test ! -e "$d/root/boot/loader/entries/cachyos-eac.conf"
check_true "pins: state stays running" grep -qx 'phase=1-running' "$d/root/var/lib/eac-arch/state"
show_log_on_fail "$before" "$d"

# --- 6. Unsupported machine: refused before any change --------------------
d="$tmp/bios"
(
    load_scenario legacy-bios
    fx_init "$d"
    scenario
    printf '0\n' > "$d/uid"
)
snapshot "$d" > "$tmp/bios.before"
rc=$(run_setup "$d" setup)
check_eq "bios: rc" 20 "$rc"
snapshot "$d" > "$tmp/bios.after"
check_true "bios: fake root unchanged" cmp -s "$tmp/bios.before" "$tmp/bios.after"

# --- 7. ESP not in fstab: refused before any change -----------------------
d="$tmp/nofstab"
build "$d" fresh-grub-nvidia fresh_grub_root
printf 'UUID=%s / ext4 rw 0 1\n' "$FX_ZERO_UUID" > "$d/root/etc/fstab"
snapshot "$d" > "$tmp/nofstab.before"
rc=$(run_setup "$d" setup)
check_eq "nofstab: rc" 20 "$rc"
snapshot "$d" > "$tmp/nofstab.after"
check_true "nofstab: fake root unchanged" cmp -s "$tmp/nofstab.before" "$tmp/nofstab.after"

# --- 8. Already set up: nothing to do ------------------------------------
d="$tmp/migrated"
build "$d" migrated
snapshot "$d" > "$tmp/migrated.before"
rc=$(run_setup "$d" setup)
check_eq "migrated: rc" 0 "$rc"
check_true "migrated: says so" grep -q 'already set up' "$d/log"
snapshot "$d" > "$tmp/migrated.after"
check_true "migrated: fake root unchanged" cmp -s "$tmp/migrated.before" "$tmp/migrated.after"

# --- 9. Commands are never run with a sysroot and no command log ----------
d="$tmp/guard"
build "$d" fresh-grub-nvidia fresh_grub_root
rc=0
printf 'setup\n' | EAC_ARCH_SYSROOT="$d/root" EAC_ARCH_FIXTURES="$d/cmd" EAC_ARCH_UID=0 NO_COLOR=1 \
    "$bin" setup > "$d/log" 2>&1 || rc=$?
check_true "guard: refuses to run commands" grep -q 'refusing to run' "$d/log"
check_true "guard: non-zero rc" test "$rc" -ne 0

printf 'setup: %d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
    exit 1
fi
