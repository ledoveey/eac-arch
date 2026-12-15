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
    fx_dir /var/lib
    fx_file "$SIGNED" "placeholder systemd-boot signed by the CachyOS EAC CA"
    fx_file "$CA" "placeholder certificate"
    fx_sparse /boot/vmlinuz-linux-cachyos-eac 16M
    fx_sparse /boot/initramfs-linux-cachyos-eac.img 64M
    printf 'Signature verification OK\n' | fx_cmd 0 sbverify --cert "$CA" /boot/vmlinuz-linux-cachyos-eac
    printf 'Signature verification OK\n' | fx_cmd 0 sbverify --cert "$CA" /boot/EFI/systemd/systemd-bootx64.efi
    printf 'gpg: error reading key: No public key\n' | fx_cmd 2 pacman-key --list-keys "$KEY"
}

PCONF=/var/lib/eac-arch/checkdb/pacman.conf
PDB=/var/lib/eac-arch/checkdb

pins_fixtures() {
    # What `pacman -Si` reports from the private databases, generated from
    # the scenario's sync database fixtures. Fixtures that a test wrote
    # itself are kept.
    local d repo name ver deps base packager
    base="$FX_CMD/$(_fixture_name pacman --config "$PCONF" --dbpath "$PDB" -Sy)"
    if [ ! -e "$base.out" ]; then
        printf '' | fx_cmd 0 pacman --config "$PCONF" --dbpath "$PDB" -Sy
    fi
    for d in "$FX_CMD"/syncdb/*/*/; do
        if [ ! -f "$d/desc" ]; then
            continue
        fi
        repo=$(basename "$(dirname "$d")")
        name=$(sed -n '/^%NAME%$/{n;p;q}' "$d/desc")
        ver=$(sed -n '/^%VERSION%$/{n;p;q}' "$d/desc")
        deps=$(awk '$0 == "%DEPENDS%" { on = 1; next } /^$/ { on = 0 } on { printf "%s  ", $0 }' "$d/desc")
        packager=$(sed -n '/^%PACKAGER%$/{n;p;q}' "$d/desc")
        base="$FX_CMD/$(_fixture_name pacman --config "$PCONF" --dbpath "$PDB" -Si "$repo/$name")"
        if [ -e "$base.out" ]; then
            continue
        fi
        {
            printf 'Repository      : %s\nName            : %s\nVersion         : %s\nDepends On      : %s\n' \
                "$repo" "$name" "$ver" "${deps:-None}"
            if [ -n "$packager" ]; then
                printf 'Packager        : %s\n' "$packager"
            fi
        } | fx_cmd 0 pacman --config "$PCONF" --dbpath "$PDB" -Si "$repo/$name"
    done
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
        pins_fixtures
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

run_setup_args() {
    # run_setup_args <dir> <stdin text> [setup args...]: like run_setup, with
    # the arguments after "setup". INTERACTIVE=1 simulates a terminal.
    local dir=$1 input=$2 rc=0
    shift 2
    printf '%s\n' "$input" | EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" \
        EAC_ARCH_UID="$(cat "$dir/uid")" EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 \
        EAC_ARCH_INTERACTIVE="${INTERACTIVE:-}" "$bin" setup "$@" > "$dir/log" 2>&1 || rc=$?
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
check_eq "grub: EAC entry (AMD microcode first)" "title   CachyOS (EAC)
linux   /vmlinuz-linux-cachyos-eac
initrd  /amd-ucode.img
initrd  /initramfs-linux-cachyos-eac.img
options cryptdevice=PARTUUID=$FX_ZERO_UUID:root root=/dev/mapper/root rw lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1" \
    "$(cat "$r/boot/loader/entries/cachyos-eac.conf" 2>/dev/null)"
check_eq "grub: normal entry (AMD microcode first)" "title   Arch Linux (linux)
linux   /vmlinuz-linux
initrd  /amd-ucode.img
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
umount /boot/efi
systemctl daemon-reload
mount /boot
pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-open-dkms linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open nvidia-open
bootctl install" "$(cat "$d/commands" 2>/dev/null)"
check_true "grub: plan names the replaced package" grep -q 'replacing nvidia-open-dkms in the same transaction (pacman asks; answer y)' "$d/log"
check_true "grub: tells how to answer pacman" grep -q 'Replaced in the same transaction: nvidia-open-dkms' "$d/log"
check_true "grub: system pacman.conf has the IgnorePkg block" \
    grep -qx 'IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx linux-cachyos-eac-zfs linux-cachyos-eac-r8125 systemd-boot-cachyos-signed cachyos-eac-signing-key' "$r/etc/pacman.conf"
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

# Running again goes to phase 2, which waits: this boot still used GRUB.
rc=$(run_setup "$d" enroll)
check_eq "grub: phase 2 waits for a systemd-boot boot" 6 "$rc"
check_true "grub: phase 2 says why" grep -q 'did not use systemd-boot' "$d/log"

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

# --- 10. Phase 2 and finish on the systemd-boot laptop --------------------
# Commands only go to the log, so the firmware variables an enrollment would
# write are faked afterwards where a step needs them.
UKI=/boot/EFI/Linux/arch-linux.efi
DBCERT=/var/lib/sbctl/keys/db/db.pem
phase2_extras() {
    laptop_pins_match
    fx_sparse "$UKI" 90M
    printf 'Signature verification OK\n' | fx_cmd 0 sbverify --cert "$DBCERT" "$UKI"
}
enrolled_db() {
    # enrolled_db <dir>: what sbctl enroll-keys would leave in db and PK.
    local FX_ROOT=$1/root
    fx_efivar_blob db "$FX_SECURITY" "Database Key / Microsoft UEFI CA 2023 / CachyOS EAC CA"
    fx_efivar_blob PK "$FX_GLOBAL" "Platform Key"
}
d="$tmp/p2"
before=$fail
build "$d" laptop-sdboot-hybrid phase2_extras
rc=$(run_setup "$d" setup)
check_eq "p2: phase 1 rc" 0 "$rc"
: > "$d/commands"
snapshot "$d" > "$tmp/p2.before"
rc=$(run_setup "$d" "" --dry-run)
check_eq "p2: dry-run rc" 0 "$rc"
snapshot "$d" > "$tmp/p2.after"
check_true "p2: dry-run changes nothing" cmp -s "$tmp/p2.before" "$tmp/p2.after"
check_true "p2: dry-run runs nothing" test ! -s "$d/commands"
check_true "p2: dry-run shows the enrollment" grep -q '\[dry-run\] sbctl enroll-keys --microsoft --custom$' "$d/log"
rc=$(run_setup "$d" no)
check_eq "p2: declined rc" 4 "$rc"
check_true "p2: declined runs nothing" test ! -s "$d/commands"
enrolled_db "$d"
rc=$(run_setup "$d" enroll)
check_eq "p2: rc" 0 "$rc"
check_eq "p2: commands" "sbctl create-keys
sbctl enroll-keys --microsoft --custom
sbctl sign -s $UKI" "$(cat "$d/commands")"
check_true "p2: EAC kernel never signed with own keys" test -z "$(grep -E 'sign.*(cachyos-eac|systemd-boot)' "$d/commands" || true)"
check_true "p2: journal has the sign undo" grep -qP "\trun\tsbctl\\\\ remove-file\\\\ ${UKI//\//\\/}\tsbctl\tsign\t-s\t" "$d/root/var/lib/eac-arch/journal"
check_eq "p2: state" "phase=2-done" "$(cat "$d/root/var/lib/eac-arch/state")"
show_log_on_fail "$before" "$d"

# Finish, before Secure Boot is enabled: waits.
rc=$(run_setup "$d" "")
check_eq "finish: waits while Secure Boot is off" 6 "$rc"
check_true "finish: says so" grep -q 'Secure Boot is not enabled' "$d/log"
# After the reboot with Secure Boot enforced.
(
    FX_ROOT=$d/root
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 1
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
)
before=$fail
rc=$(run_setup "$d" "")
check_eq "finish: rc" 0 "$rc"
check_eq "finish: state" "phase=complete" "$(cat "$d/root/var/lib/eac-arch/state")"
check_true "finish: shows how to boot EAC" grep -q 'boot-loader-entry=cachyos-eac.conf' "$d/log"
check_true "finish: dbx warning" grep -q 'fwupdmgr' "$d/log"
show_log_on_fail "$before" "$d"
rc=$(run_setup "$d" "")
check_eq "complete: rc" 0 "$rc"
check_true "complete: says so" grep -q 'Setup is complete' "$d/log"

# --- 11. Phase 2 variants ---------------------------------------------------
phase1_done() {
    phase2_extras
    fx_file /var/lib/eac-arch/state "phase=1-done"
    fx_file /boot/EFI/systemd/systemd-bootx64.efi "placeholder systemd-boot signed by the CachyOS EAC CA"
}
# Not in Setup Mode and no sbctl keys: waits for the firmware visit.
not_cleared() {
    phase1_done
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
}
d="$tmp/p2-not-cleared"
build "$d" laptop-sdboot-hybrid not_cleared
rc=$(run_setup "$d" enroll)
check_eq "p2 not cleared: rc" 6 "$rc"
check_true "p2 not cleared: shows the firmware steps" grep -q 'Find the Secure Boot key management' "$d/log"
check_true "p2 not cleared: runs nothing" test ! -e "$d/commands"
# Not in Setup Mode, sbctl keys present: append the CachyOS CA only.
append_mode() {
    not_cleared
    fx_file /var/lib/sbctl/keys/KEK/KEK.key "placeholder"
    fx_file /var/lib/sbctl/keys/db/db.key "placeholder"
    fx_efivar_blob db "$FX_SECURITY" "Database Key / CachyOS EAC CA"
}
d="$tmp/p2-append"
build "$d" laptop-sdboot-hybrid append_mode
rc=$(run_setup "$d" enroll)
check_eq "p2 append: rc" 0 "$rc"
check_eq "p2 append: commands" "sbctl enroll-keys --append --partial db --custom --ignore-immutable
sbctl sign -s $UKI" "$(cat "$d/commands" 2>/dev/null)"
# Firmware default keys, generic vendor: --firmware-builtin.
builtin_keys() {
    phase1_done
    fx_efivar_blob dbDefault "$FX_GLOBAL" "Microsoft Corporation UEFI CA 2011"
}
d="$tmp/p2-builtin"
build "$d" laptop-sdboot-hybrid builtin_keys
enrolled_db "$d"
rc=$(run_setup "$d" enroll)
check_eq "p2 builtin: rc" 0 "$rc"
check_true "p2 builtin: --firmware-builtin" grep -qx 'sbctl enroll-keys --microsoft --custom --firmware-builtin' "$d/commands"
# Enrollment did not put the CachyOS CA into db: verification fails.
d="$tmp/p2-no-ca"
build "$d" laptop-sdboot-hybrid phase1_done
rc=$(run_setup "$d" enroll)
check_eq "p2 no CA: rc" 5 "$rc"
check_true "p2 no CA: says so" grep -q 'CachyOS EAC CA is not in db' "$d/log"
check_eq "p2 no CA: state" "phase=2-running" "$(cat "$d/root/var/lib/eac-arch/state")"

# --- 12. Commands are never run with a sysroot and no command log ----------
d="$tmp/guard"
build "$d" fresh-grub-nvidia fresh_grub_root
rc=0
printf 'setup\n' | EAC_ARCH_SYSROOT="$d/root" EAC_ARCH_FIXTURES="$d/cmd" EAC_ARCH_UID=0 NO_COLOR=1 \
    "$bin" setup > "$d/log" 2>&1 || rc=$?
check_true "guard: refuses to run commands" grep -q 'refusing to run' "$d/log"
check_true "guard: non-zero rc" test "$rc" -ne 0

# --- 13. Rollback ------------------------------------------------------------
run_rollback() {
    # run_rollback <dir> <stdin text> [args...]
    local dir=$1 input=$2 rc=0
    shift 2
    printf '%s\n' "$input" | EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" \
        EAC_ARCH_UID="$(cat "$dir/uid")" EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 \
        "$bin" "$@" rollback > "$dir/log" 2>&1 || rc=$?
    printf '%s' "$rc"
}
snapshot_sys() {
    # The fake root without eac-arch's own state and the kernel that
    # rollback copies back from /usr/lib/modules.
    (cd "$1/root" && find . -path ./var/lib/eac-arch -prune -o -path ./boot/vmlinuz-linux -prune -o -printf '%p %m\n' | sort &&
        find . -path ./var/lib/eac-arch -prune -o -path ./boot/vmlinuz-linux -prune -o -type f -exec sha256sum {} + | sort)
}
grub_modules() {
    fresh_grub_root
    fx_file /usr/lib/modules/6.18.1-arch1-1/pkgbase linux
    fx_file /usr/lib/modules/6.18.1-arch1-1/vmlinuz "placeholder installed kernel"
}

# Nothing to roll back on a machine setup never touched.
d="$tmp/rb-none"
build "$d" fresh-grub-nvidia grub_modules
rc=$(run_rollback "$d" rollback)
check_eq "rollback none: rc" 0 "$rc"
check_true "rollback none: says so" grep -q 'Nothing to roll back' "$d/log"

# Phase 1 on GRUB with an ESP move, then rolled back.
d="$tmp/rb-grub"
before=$fail
build "$d" fresh-grub-nvidia grub_modules
snapshot_sys "$d" > "$tmp/rb-grub.before"
rc=$(run_setup "$d" setup)
check_eq "rollback grub: setup rc" 0 "$rc"
: > "$d/commands"
snapshot "$d" > "$tmp/rb-grub.mid"
rc=$(run_rollback "$d" "" --dry-run)
check_eq "rollback grub: dry-run rc" 0 "$rc"
snapshot "$d" > "$tmp/rb-grub.mid2"
check_true "rollback grub: dry-run changes nothing" cmp -s "$tmp/rb-grub.mid" "$tmp/rb-grub.mid2"
check_true "rollback grub: dry-run runs nothing" test ! -s "$d/commands"
check_true "rollback grub: plan lists the fstab" grep -q 'restore /etc/fstab' "$d/log"
rc=$(run_rollback "$d" no)
check_eq "rollback grub: declined rc" 4 "$rc"
snapshot "$d" > "$tmp/rb-grub.mid3"
check_true "rollback grub: declined changes nothing" cmp -s "$tmp/rb-grub.mid" "$tmp/rb-grub.mid3"
rc=$(run_rollback "$d" rollback)
check_eq "rollback grub: rc" 0 "$rc"
check_eq "rollback grub: commands, newest first" "bootctl remove
pacman -Rns linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open
umount /boot
systemctl daemon-reload
mount /boot/efi
pacman-key --delete $KEY
mkinitcpio -P" "$(cat "$d/commands")"
snapshot_sys "$d" > "$tmp/rb-grub.after"
if cmp -s "$tmp/rb-grub.before" "$tmp/rb-grub.after"; then
    pass=$((pass + 1))
else
    printf 'FAIL: rollback grub: system files back to the state before setup\n'
    diff "$tmp/rb-grub.before" "$tmp/rb-grub.after" | sed 's/^/      | /'
    fail=$((fail + 1))
fi
check_eq "rollback grub: installed kernel copied back" "placeholder installed kernel" "$(cat "$d/root/boot/vmlinuz-linux")"
check_true "rollback grub: state removed" test ! -e "$d/root/var/lib/eac-arch/state"
show_log_on_fail "$before" "$d"
rc=$(run_rollback "$d" rollback)
check_eq "rollback grub: second run has nothing to do" 0 "$rc"

# Phase 2 and finish on the laptop, rolled back phase by phase.
d="$tmp/rb-p2"
before=$fail
build "$d" laptop-sdboot-hybrid phase2_extras
snapshot_sys "$d" > "$tmp/rb-p2.before"
rc=$(run_setup "$d" setup)
check_eq "rollback p2: phase 1 rc" 0 "$rc"
enrolled_db "$d"
rc=$(run_setup "$d" enroll)
check_eq "rollback p2: phase 2 rc" 0 "$rc"
(
    FX_ROOT=$d/root
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 1
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
)
rc=$(run_setup "$d" "")
check_eq "rollback p2: finish rc" 0 "$rc"
: > "$d/commands"
rc=$(run_rollback "$d" rollback)
check_eq "rollback p2: phase 2 rollback rc" 0 "$rc"
check_eq "rollback p2: commands" "sbctl remove-file $UKI" "$(cat "$d/commands")"
check_true "rollback p2: tells about the firmware keys" grep -q 'Restore factory keys' "$d/log"
check_eq "rollback p2: state" "phase=1-done" "$(cat "$d/root/var/lib/eac-arch/state")"
rc=$(run_rollback "$d" rollback)
check_eq "rollback p2: phase 1 refused while Secure Boot is enforced" 6 "$rc"
check_true "rollback p2: says why" grep -q 'Turn Secure Boot off' "$d/log"
(
    FX_ROOT=$d/root
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 0
)
# The enrolled keys stay (firmware variables), so they are left out of the
# comparison; everything else must be as before.
rm -f "$d/root/sys/firmware/efi/efivars/db-$FX_SECURITY" "$d/root/sys/firmware/efi/efivars/PK-$FX_GLOBAL"
fx_reset_vars() {
    local FX_ROOT=$d/root
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 1
}
fx_reset_vars
: > "$d/commands"
rc=$(run_rollback "$d" rollback)
check_eq "rollback p2: phase 1 rollback rc" 0 "$rc"
check_eq "rollback p2: phase 1 commands" "pacman -Rns linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open
pacman-key --delete $KEY" "$(cat "$d/commands")"
snapshot_sys "$d" > "$tmp/rb-p2.after"
if cmp -s "$tmp/rb-p2.before" "$tmp/rb-p2.after"; then
    pass=$((pass + 1))
else
    printf 'FAIL: rollback p2: system files back to the state before setup\n'
    diff "$tmp/rb-p2.before" "$tmp/rb-p2.after" | sed 's/^/      | /'
    fail=$((fail + 1))
fi
show_log_on_fail "$before" "$d"

# A rollback that fails half way continues where it stopped.
d="$tmp/rb-resume"
before=$fail
build "$d" fresh-grub-nvidia grub_modules
rc=$(run_setup "$d" setup)
check_eq "rollback resume: setup rc" 0 "$rc"
saved=$(find "$d/root/var/lib/eac-arch/backup" -path '*/etc/pacman.conf.2' -print -quit)
mv "$saved" "$saved.away"
: > "$d/commands"
rc=$(run_rollback "$d" rollback)
check_eq "rollback resume: fails on the missing backup" 1 "$rc"
check_true "rollback resume: state kept" grep -qx 'phase=1-done' "$d/root/var/lib/eac-arch/state"
mv "$saved.away" "$saved"
rc=$(run_rollback "$d" rollback)
check_eq "rollback resume: rc" 0 "$rc"
check_eq "rollback resume: every undo command ran once" 1 "$(grep -c '^bootctl remove$' "$d/commands")"
check_eq "rollback resume: the remaining ones too" 1 "$(grep -c '^pacman-key --delete' "$d/commands")"
show_log_on_fail "$before" "$d"

# Running the EAC kernel: phase 1 rollback refused.
d="$tmp/rb-eac"
build "$d" fresh-grub-nvidia grub_modules
rc=$(run_setup "$d" setup)
printf '7.3.7-3-cachyos-eac\n' > "$d/cmd/uname_-r.out"
rc=$(run_rollback "$d" rollback)
check_eq "rollback eac kernel: refused" 6 "$rc"

# --- 14. Update ----------------------------------------------------------------
run_cmd() {
    # run_cmd <dir> <command> [args...]: eac-arch <command> on the machine.
    local dir=$1 rc=0
    shift
    EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" EAC_ARCH_UID="$(cat "$dir/uid")" \
        EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 "$bin" "$@" > "$dir/log" 2>&1 < /dev/null || rc=$?
    printf '%s' "$rc"
}
CONF=$PCONF
CHECKDB=$PDB
update_repo() {
    # update_repo <nvidia-utils version in [extra]>: what pacman -Si reports
    # from the private databases.
    printf '' | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Sy
    printf 'Repository      : cachyos\nName            : systemd-boot-cachyos-signed\nVersion         : 262.2_1-1\nDepends On      : systemd=262.2-1\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/systemd-boot-cachyos-signed
    printf 'Repository      : core\nName            : systemd\nVersion         : 262.2-1\nDepends On      : acl  libacl.so=1-64\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si core/systemd
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-nvidia-open\nVersion         : 7.3.7-3\nDepends On      : linux-cachyos-eac=7.3.7-3  nvidia-utils=620.85.02\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-open
    printf 'Repository      : extra\nName            : nvidia-utils\nVersion         : %s\n' "$1" \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si extra/nvidia-utils
}
installed_machine() {
    # The laptop after setup: EAC packages installed, eac-arch config present.
    phase2_extras
    fx_file /var/lib/eac-arch/state "phase=complete"
    fx_file /boot/EFI/systemd/systemd-bootx64.efi "placeholder systemd-boot signed by the CachyOS EAC CA"
    fx_file /etc/eac-arch/pacman.conf "[options]"
    fx_file /boot/loader/entries/cachyos-eac.conf "title   CachyOS (EAC)
linux   /vmlinuz-linux-cachyos-eac
initrd  /initramfs-linux-cachyos-eac.img
options root=UUID=$FX_ZERO_UUID rw lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1"
    printf 'linux-cachyos-eac 7.3.7-3\nlinux-cachyos-eac-nvidia-open 7.3.7-3\nsystemd-boot-cachyos-signed 262.2_1-1\ncachyos-eac-signing-key 1-2\n' \
        >> "$FX_CMD/pacman_-Q.out"
    update_repo 620.85.02-1
}
d="$tmp/up"
before=$fail
build "$d" laptop-sdboot-hybrid installed_machine
rc=$(run_cmd "$d" --dry-run update)
check_eq "update dry-run: rc" 0 "$rc"
check_true "update dry-run: runs nothing" test ! -e "$d/commands"
check_true "update dry-run: shows the transaction" grep -q '\[dry-run\] pacman --config /etc/eac-arch/pacman.conf -Syu$' "$d/log"
# A new signed systemd-boot arrives with the update.
printf 'newer placeholder systemd-boot\n' > "$d/root$SIGNED"
rc=$(run_cmd "$d" update)
check_eq "update: rc" 0 "$rc"
check_eq "update: one transaction, nothing else" "pacman --config /etc/eac-arch/pacman.conf -Syu" "$(cat "$d/commands")"
check_true "update: new systemd-boot copied to the ESP" cmp -s "$d/root$SIGNED" "$d/root/boot/EFI/systemd/systemd-bootx64.efi"
check_true "update: config regenerated with [cachyos] last" grep -qx '\[cachyos\]' "$d/root/etc/eac-arch/pacman.conf"
check_true "update: private database path links the local db" test -L "$d/root$CHECKDB/local"
show_log_on_fail "$before" "$d"

# Arch is ahead of CachyOS: wait, change nothing.
pins_behind() {
    installed_machine
    update_repo 620.90.01-1
}
d="$tmp/up-wait"
build "$d" laptop-sdboot-hybrid pins_behind
rc=$(run_cmd "$d" update)
check_eq "update wait: rc" 21 "$rc"
check_true "update wait: no transaction" test ! -e "$d/commands"
check_true "update wait: names the mismatch" grep -q 'needs nvidia-utils=620.85.02, but \[extra\] has 620.90.01-1' "$d/log"

# Not set up yet.
d="$tmp/up-none"
build "$d" laptop-sdboot-hybrid laptop_pins_match
rc=$(run_cmd "$d" update)
check_eq "update without setup: rc" 1 "$rc"
check_true "update without setup: says so" grep -q 'run sudo eac-arch setup first' "$d/log"

# --- 15. Status ------------------------------------------------------------------
d="$tmp/st"
build "$d" laptop-sdboot-hybrid phase2_extras
printf '1000\n' > "$d/uid"
rc=$(run_cmd "$d" status --porcelain)
check_eq "status fresh: rc" 0 "$rc"
check_eq "status fresh: porcelain" "phase	none
next	not started: run eac-arch check, then sudo eac-arch setup
secure-boot	setup-mode
journal	0" "$(cat "$d/log")"
printf '0\n' > "$d/uid"
rc=$(run_setup "$d" setup)
printf '1000\n' > "$d/uid"
rc=$(run_cmd "$d" status)
check_eq "status after phase 1, as a normal user: rc" 0 "$rc"
check_true "status after phase 1: phase" grep -qx 'Setup:        phase 1 done' "$d/log"
check_true "status after phase 1: next step" grep -q '^Next:         firmware visit' "$d/log"
check_true "status after phase 1: journal" grep -qE '^Journal:      [0-9]+ entries' "$d/log"

# --- 16. Microcode in the EAC entry --------------------------------------------
both_ucode() {
    laptop_pins_match
    fx_sparse /boot/intel-ucode.img 8M
    fx_sparse /boot/amd-ucode.img 100K
}
d="$tmp/ucode"
build "$d" laptop-sdboot-hybrid both_ucode
rc=$(run_setup "$d" setup)
check_eq "ucode: rc" 0 "$rc"
check_eq "ucode: only the image for this CPU (Intel), before the initramfs" "initrd  /intel-ucode.img
initrd  /initramfs-linux-cachyos-eac.img" "$(grep '^initrd' "$d/root/boot/loader/entries/cachyos-eac.conf")"
# Unknown CPU vendor: every image present is used.
d="$tmp/ucode-vendor"
build "$d" laptop-sdboot-hybrid both_ucode
sed -i 's/^vendor_id.*/vendor_id\t: ExampleVendor/' "$d/root/proc/cpuinfo"
rm -f "$d/root/boot/amd-ucode.img"
rc=$(run_setup "$d" setup)
check_eq "ucode unknown vendor: every image present is listed" "initrd  /intel-ucode.img
initrd  /initramfs-linux-cachyos-eac.img" "$(grep '^initrd' "$d/root/boot/loader/entries/cachyos-eac.conf")"
check_eq "ucode unknown vendor: rc" 0 "$rc"

# --- 17. Pins and backups after the first real run ----------------------------
# Arch is ahead (laptop: nvidia-utils newer than the pin): wait for CachyOS,
# and the system's databases are never synced.
d="$tmp/pins-ahead"
build "$d" laptop-sdboot-hybrid
printf 'UUID=0000-0000 /boot vfat rw 0 2\n' > "$d/root/etc/fstab"
rc=$(run_setup "$d" setup)
check_eq "pins ahead: rc" 21 "$rc"
check_true "pins ahead: says Arch is ahead" grep -q 'Arch is ahead' "$d/log"
check_true "pins ahead: system databases not synced" test -z "$(grep -e '-Sy' "$d/commands" 2>/dev/null || true)"
# shellcheck disable=SC2016
check_true "pins ahead: private config has the CachyOS server" grep -q '^Server = https://mirror.cachyos.org/repo/\$arch/\$repo$' "$d/root$PCONF"
check_true "pins ahead: private database path links the local db" test -L "$d/root$PDB/local"
# Arch is behind (mirror lags): say so, not "wait for CachyOS".
arch_behind() {
    laptop_pins_match
    rm -rf "$FX_CMD/syncdb/extra"
    fx_syncdb extra nvidia-utils 620.73.04-1
}
d="$tmp/pins-behind"
build "$d" laptop-sdboot-hybrid arch_behind
rc=$(run_setup "$d" setup)
check_eq "pins behind: rc" 21 "$rc"
check_true "pins behind: says Arch is behind" grep -q 'Arch is behind' "$d/log"
check_true "pins behind: names the versions" grep -q 'needs nvidia-utils=620.85.02, but \[extra\] has 620.73.04-1' "$d/log"
check_true "pins behind: no CachyOS rebuild message" test -z "$(grep 'CachyOS has not rebuilt' "$d/log" || true)"
# A backup that fails stops setup before anything else changes.
d="$tmp/backup-fails"
build "$d" fresh-grub-nvidia fresh_grub_root
cp "$d/root/etc/pacman.conf" "$tmp/pacman.conf.orig"
chmod 000 "$d/root/etc/default/grub"
rc=$(run_setup "$d" setup)
chmod 644 "$d/root/etc/default/grub"
check_eq "backup fails: rc" 1 "$rc"
check_true "backup fails: says which" grep -q 'could not back up /etc/default/grub' "$d/log"
check_true "backup fails: nothing run" test ! -e "$d/commands"
check_true "backup fails: pacman.conf unchanged" cmp -s "$tmp/pacman.conf.orig" "$d/root/etc/pacman.conf"

# --- 18. ESP move when the ESP at /boot/efi was backed up first -------------------
# The backup of the ESP (boot/efi/EFI/BOOT) makes the later backup of /boot a
# numbered copy (boot.2); the kernel copies must come from there.
esp_with_fallback() {
    fresh_grub_root
    fx_file /boot/efi/EFI/BOOT/BOOTX64.EFI "placeholder firmware fallback loader"
}
d="$tmp/esp-collision"
before=$fail
build "$d" fresh-grub-nvidia esp_with_fallback
rc=$(run_setup "$d" setup)
check_eq "esp collision: rc" 0 "$rc"
check_true "esp collision: /boot backed up as a numbered copy" grep -qP '\tbackup\t/boot\t\S+/boot\.2$' "$d/root/var/lib/eac-arch/journal"
show_log_on_fail "$before" "$d"

# A run that stopped right after mounting the ESP at /boot (the bug above):
# the next run finishes the move: kernel and microcode copies, presets.
interrupted_move() {
    laptop_pins_match
    local bk=/var/lib/eac-arch/backup/phase1-20260101T000000Z
    fx_file /var/lib/eac-arch/state "phase=1-running"
    fx_file /etc/mkinitcpio.d/linux.preset 'PRESETS=(default)
default_uki="/boot/efi/EFI/Linux/arch-linux.efi"'
    fx_sparse /boot/EFI/Linux/arch-linux.efi 90M
    fx_file "$bk/boot.2/intel-ucode.img" "placeholder microcode"
    fx_file "$bk/boot.2/vmlinuz-linux" "placeholder kernel"
    {
        printf '2026-01-01T00:00:00Z\tphase1\tbackup\t/boot\t%s/boot.2\n' "$bk"
        printf '2026-01-01T00:00:00Z\tphase1\trun\tmount\\ /boot/efi\tumount\t/boot/efi\n'
        printf '2026-01-01T00:00:00Z\tphase1\twrite\t/etc/fstab\t%s/etc/fstab.2\n' "$bk"
        printf '2026-01-01T00:00:00Z\tphase1\trun\tumount\\ /boot\tmount\t/boot\n'
    } | fx_file /var/lib/eac-arch/journal
}
d="$tmp/esp-resume"
before=$fail
build "$d" laptop-sdboot-hybrid interrupted_move
# The dry run plans the same EAC entry as the real run: the microcode it
# would copy counts.
rc=$(run_setup "$d" "" --dry-run)
check_eq "esp resume dry-run: rc" 0 "$rc"
check_true "esp resume dry-run: plans the microcode copy" grep -q 'copy .*/boot.2/intel-ucode.img -> /boot/intel-ucode.img' "$d/log"
check_true "esp resume dry-run: EAC entry loads the microcode" grep -qx '    initrd  /intel-ucode.img' "$d/log"
check_true "esp resume dry-run: no missing-microcode warning" test -z "$(grep 'No CPU microcode image' "$d/log" || true)"
rc=$(run_setup "$d" setup)
check_eq "esp resume: rc" 0 "$rc"
check_true "esp resume: says it finishes the move" grep -q 'Finishing the ESP move from /boot/efi' "$d/log"
check_eq "esp resume: microcode copied to the ESP" "placeholder microcode" "$(cat "$d/root/boot/intel-ucode.img" 2>/dev/null)"
check_eq "esp resume: kernel copied to the ESP" "placeholder kernel" "$(cat "$d/root/boot/vmlinuz-linux" 2>/dev/null)"
check_true "esp resume: preset points to the new mount point" grep -qx 'default_uki="/boot/EFI/Linux/arch-linux.efi"' "$d/root/etc/mkinitcpio.d/linux.preset"
check_true "esp resume: EAC entry loads the microcode" grep -qx 'initrd  /intel-ucode.img' "$d/root/boot/loader/entries/cachyos-eac.conf"
check_true "esp resume: no second move" test -z "$(grep -E '^(u?mount) ' "$d/commands" || true)"
show_log_on_fail "$before" "$d"

# --- 19. ESP space after phase 1 -------------------------------------------------
# Phase 1 put the EAC kernel and initramfs on the ESP; phase 2 must not ask
# for that space again.
eac_installed_small_esp() {
    phase1_done
    printf 'linux-cachyos-eac 7.3.7-3\nlinux-cachyos-eac-nvidia-open 7.3.7-3\nsystemd-boot-cachyos-signed 262.2_1-1\ncachyos-eac-signing-key 1-2\n' \
        >> "$FX_CMD/pacman_-Q.out"
    printf 'Mounted on Avail Size\n/ 100000000000 500000000000\n/boot 120000000 850000000\n' \
        | fx_cmd 0 df -l -B1 --output=target,avail,size
}
d="$tmp/space-p2"
build "$d" laptop-sdboot-hybrid eac_installed_small_esp
enrolled_db "$d"
rc=$(run_setup "$d" enroll)
check_eq "space p2: phase 2 runs with 114 MiB free" 0 "$rc"
check_true "space p2: no space blocker" test -z "$(grep 'ESP: only' "$d/log" || true)"
# Very little space left: a warning in check, never a blocker.
eac_installed_full_esp() {
    eac_installed_small_esp
    printf 'Mounted on Avail Size\n/ 100000000000 500000000000\n/boot 20000000 850000000\n' \
        | fx_cmd 0 df -l -B1 --output=target,avail,size
}
d="$tmp/space-full"
build "$d" laptop-sdboot-hybrid eac_installed_full_esp
rc=0
EAC_ARCH_SYSROOT="$d/root" EAC_ARCH_FIXTURES="$d/cmd" EAC_ARCH_UID=0 NO_COLOR=1 \
    "$bin" check --porcelain > "$d/log" 2>&1 || rc=$?
check_true "space full: warning" grep -qP '^warn\tboot\tesp.space-tight$' "$d/log"
check_true "space full: not unsupported" test -z "$(grep -P '^verdict\tunsupported$' "$d/log" || true)"

# --- 20. Play ----------------------------------------------------------------------
run_play() {
    # run_play <dir> <stdin text> [args...]
    local dir=$1 input=$2 rc=0
    shift 2
    printf '%s\n' "$input" | EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" \
        EAC_ARCH_UID=1000 EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 \
        "$bin" "$@" > "$dir/log" 2>&1 || rc=$?
    printf '%s' "$rc"
}
ready_to_play() {
    phase2_extras
    fx_file /var/lib/eac-arch/state "phase=complete"
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 1
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
    printf 'arch-linux.efi\ncachyos-eac.conf\nauto-reboot-to-firmware-setup\n' \
        | fx_cmd 0 systemctl reboot --boot-loader-entry=help
}
d="$tmp/play"
build "$d" laptop-sdboot-hybrid ready_to_play
rc=$(run_play "$d" "" --dry-run play)
check_eq "play dry-run: rc" 0 "$rc"
check_true "play dry-run: shows the reboot" grep -q '\[dry-run\] systemctl reboot --boot-loader-entry=cachyos-eac.conf$' "$d/log"
check_true "play dry-run: runs nothing" test ! -e "$d/commands"
rc=$(run_play "$d" "n" play)
check_eq "play declined: rc" 4 "$rc"
check_true "play declined: runs nothing" test ! -e "$d/commands"
rc=$(run_play "$d" "y" play)
check_eq "play: rc" 0 "$rc"
check_eq "play: one-shot reboot into the EAC entry" "systemctl reboot --boot-loader-entry=cachyos-eac.conf" "$(cat "$d/commands")"
rm -f "$d/commands"
rc=$(run_play "$d" "" play --yes)
check_eq "play --yes: rc" 0 "$rc"
check_true "play --yes: reboots without asking" test -s "$d/commands"
# Not ready: setup not complete, Secure Boot off, entry unknown.
play_not_complete() {
    ready_to_play
    fx_file /var/lib/eac-arch/state "phase=2-done"
}
d="$tmp/play-incomplete"
build "$d" laptop-sdboot-hybrid play_not_complete
rc=$(run_play "$d" "" play --yes)
check_eq "play before setup is complete: rc" 6 "$rc"
check_true "play before setup is complete: runs nothing" test ! -e "$d/commands"
play_sb_off() {
    ready_to_play
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 0
}
d="$tmp/play-sb-off"
build "$d" laptop-sdboot-hybrid play_sb_off
rc=$(run_play "$d" "" play --yes)
check_eq "play with Secure Boot off: rc" 6 "$rc"
check_true "play with Secure Boot off: says so" grep -q 'Secure Boot is not enforced' "$d/log"
play_no_entry() {
    ready_to_play
    printf 'arch-linux.efi\n' | fx_cmd 0 systemctl reboot --boot-loader-entry=help
}
d="$tmp/play-no-entry"
build "$d" laptop-sdboot-hybrid play_no_entry
rc=$(run_play "$d" "" play --yes)
check_eq "play without the entry: rc" 6 "$rc"
check_true "play without the entry: runs nothing" test ! -e "$d/commands"
# Already in the EAC boot.
d="$tmp/play-in-eac"
build "$d" laptop-sdboot-hybrid ready_to_play
printf '7.3.7-3-cachyos-eac\n' > "$d/cmd/uname_-r.out"
rc=$(run_play "$d" "" play --yes)
check_eq "play in the EAC boot: rc" 0 "$rc"
check_true "play in the EAC boot: no reboot" test ! -e "$d/commands"

# --- 21. Finish message is accurate ---------------------------------------------
d="$tmp/finish-msg"
build "$d" laptop-sdboot-hybrid phase2_extras
fx_state_2done() {
    local FX_ROOT=$d/root
    fx_file /var/lib/eac-arch/state "phase=2-done"
}
fx_state_2done
rc=$(run_setup "$d" "")
check_eq "finish with Secure Boot off: rc" 6 "$rc"
check_true "finish with Secure Boot off: never claims Secure Boot" test -z "$(grep 'boots with Secure Boot' "$d/log" || true)"

# --- 22. Game fix: Fortnite on NVIDIA ---------------------------------------------
FIXF=/home/user/.config/environment.d/eac-arch-vkd3d.conf
finish_ready() {
    phase2_extras
    fx_file /var/lib/eac-arch/state "phase=2-done"
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 1
    fx_efivar_u8 SetupMode "$FX_GLOBAL" 0
    fx_efivar_blob db "$FX_SECURITY" "Database Key / Microsoft UEFI CA 2023 / CachyOS EAC CA"
}
# Offered at the end of setup, for the user who ran sudo, owned by them.
d="$tmp/fix-finish"
before=$fail
build "$d" laptop-sdboot-hybrid finish_ready
rc=$(SUDO_USER=user run_setup "$d" "y")
check_eq "fix finish: rc" 0 "$rc"
check_true "fix finish: offered" grep -q 'Apply the Fortnite workaround for NVIDIA?' "$d/log"
check_eq "fix finish: file content" "VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains" "$(grep -v '^#' "$d/root$FIXF" 2>/dev/null)"
check_eq "fix finish: every created path is given to the user" "chown user: /home/user/.config
chown user: /home/user/.config/environment.d
chown user: $FIXF" "$(grep '^chown' "$d/commands" 2>/dev/null)"
check_true "fix finish: nothing in root's home" test ! -e "$d/root/root"
check_true "fix finish: says it needs a new login" grep -q 'after you log out and back in' "$d/log"
show_log_on_fail "$before" "$d"
# check sees it as applied.
rc=0
EAC_ARCH_SYSROOT="$d/root" EAC_ARCH_FIXTURES="$d/cmd" EAC_ARCH_UID=1000 NO_COLOR=1 \
    "$bin" check --porcelain > "$d/check" 2>&1 || rc=$?
check_true "fix finish: check reports it applied" grep -qP '^ok\tgpu\tfix.fortnite-nvidia$' "$d/check"
# Rollback of phase 2 removes it.
(
    FX_ROOT=$d/root
    fx_efivar_u8 SecureBoot "$FX_GLOBAL" 1
)
rc=$(run_rollback "$d" rollback)
check_eq "fix rollback: rc" 0 "$rc"
check_true "fix rollback: file removed" test ! -e "$d/root$FIXF"

# Declined, run as root without sudo, and without NVIDIA: nothing written.
d="$tmp/fix-declined"
build "$d" laptop-sdboot-hybrid finish_ready
rc=$(SUDO_USER=user run_setup "$d" "n")
check_eq "fix declined: setup still completes" 0 "$rc"
check_true "fix declined: no file" test ! -e "$d/root$FIXF"
d="$tmp/fix-root"
build "$d" laptop-sdboot-hybrid finish_ready
rc=$(SUDO_USER='' run_setup "$d" "y")
check_eq "fix as plain root: setup completes" 0 "$rc"
check_true "fix as plain root: not offered" test -z "$(grep 'Fortnite' "$d/log" || true)"
check_true "fix as plain root: nothing in root's home" test ! -e "$d/root/root"
no_nvidia() {
    finish_ready
    rm -rf "$FX_ROOT/sys/bus/pci/devices/0000:01:00.0"
}
d="$tmp/fix-amd"
build "$d" laptop-sdboot-hybrid no_nvidia
rc=$(SUDO_USER=user run_setup "$d" "" --dry-run)
check_eq "fix without NVIDIA: dry-run rc" 0 "$rc"
check_true "fix without NVIDIA: not offered" test -z "$(grep 'Fortnite' "$d/log" || true)"
d="$tmp/fix-dry"
build "$d" laptop-sdboot-hybrid finish_ready
rc=$(SUDO_USER=user run_setup "$d" "" --dry-run)
check_true "fix dry-run with NVIDIA: shows the file" grep -q "create $FIXF" "$d/log"
check_true "fix dry-run with NVIDIA: writes nothing" test ! -e "$d/root$FIXF"

# The fix command.
run_fix() {
    # run_fix <dir> [args...]: sudo eac-arch fix ... by "user".
    local dir=$1 rc=0
    shift
    SUDO_USER=user EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" EAC_ARCH_UID=0 \
        EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 "$bin" "$@" > "$dir/log" 2>&1 < /dev/null || rc=$?
    printf '%s' "$rc"
}
d="$tmp/fix-cmd"
build "$d" laptop-sdboot-hybrid phase2_extras
check_eq "fix list: missing" "fortnite-nvidia	missing	(for user)" "$(run_fix "$d" fix list >/dev/null; cat "$d/log")"
rc=$(run_fix "$d" fix apply fortnite-nvidia -y)
check_eq "fix apply: rc" 0 "$rc"
check_true "fix apply: file written" test -f "$d/root$FIXF"
check_true "fix apply: journaled" grep -qP "\tfix\twrite\t${FIXF//\//\\/}\t-$" "$d/root/var/lib/eac-arch/journal"
rc=$(run_fix "$d" fix apply fortnite-nvidia -y)
check_eq "fix apply again: rc" 0 "$rc"
check_true "fix apply again: already applied" grep -q 'Already applied' "$d/log"
rc=$(run_fix "$d" fix remove fortnite-nvidia)
check_eq "fix remove: rc" 0 "$rc"
check_true "fix remove: file gone" test ! -e "$d/root$FIXF"
rc=0
SUDO_USER=user EAC_ARCH_SYSROOT="$d/root" EAC_ARCH_FIXTURES="$d/cmd" EAC_ARCH_UID=1000 NO_COLOR=1 \
    "$bin" fix apply fortnite-nvidia -y > "$d/log" 2>&1 || rc=$?
check_eq "fix apply without sudo: refused" 1 "$rc"
# A file that eac-arch did not write is never removed; an existing setting is never overridden.
mkdir -p "$d/root/home/user/.config/environment.d"
printf 'VKD3D_DISABLE_EXTENSIONS=VK_EXT_example\n' > "$d/root$FIXF"
rc=$(run_fix "$d" fix remove fortnite-nvidia)
check_eq "fix remove foreign file: refused" 1 "$rc"
check_true "fix remove foreign file: kept" test -f "$d/root$FIXF"
rm -f "$d/root$FIXF"
printf 'VKD3D_DISABLE_EXTENSIONS=VK_EXT_example\n' > "$d/root/home/user/.config/environment.d/50-mine.conf"
rc=$(run_fix "$d" fix apply fortnite-nvidia -y)
check_eq "fix apply over an existing setting: refused" 1 "$rc"
check_true "fix apply over an existing setting: nothing written" test ! -e "$d/root$FIXF"

# --- 23. ZFS ----------------------------------------------------------------------
zfs_fstab() {
    printf 'rpool/ROOT/arch / zfs rw 0 0\nUUID=0000-0000 /boot vfat rw,umask=0077 0 2\n' | fx_file /etc/fstab
    fx_file /boot/EFI/systemd/systemd-bootx64.efi "placeholder systemd-boot"
}
zfs_pkg_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-zfs"

# Prebuilt module, root on ZFS: the dry run names the module and why.
d="$tmp/zfs-dry"
before=$fail
build "$d" zfs-prebuilt-root zfs_fstab
snapshot "$d" > "$tmp/zfs-dry.before"
rc=$(run_setup "$d" "" --dry-run)
check_eq "zfs dry-run: rc" 0 "$rc"
snapshot "$d" > "$tmp/zfs-dry.after"
check_true "zfs dry-run: fake root unchanged" cmp -s "$tmp/zfs-dry.before" "$tmp/zfs-dry.after"
check_true "zfs dry-run: runs nothing" test ! -e "$d/commands"
check_true "zfs dry-run: plan installs the module" grep -q 'install: .* linux-cachyos-eac-zfs$' "$d/log"
check_true "zfs dry-run: ZFS notice" grep -q 'ZFS: linux-cachyos-eac-zfs is included because ZFS is in use' "$d/log"
check_true "zfs dry-run: names the signals" grep -q 'Detected by: packages: zfs-linux zfs-utils; zfs kernel module loaded; imported pools: rpool; root file system on ZFS (rpool/ROOT/arch)' "$d/log"
check_true "zfs dry-run: root on ZFS note" grep -q 'The root file system is on ZFS' "$d/log"
check_true "zfs dry-run: transaction shown" grep -qF "[dry-run] ${zfs_pkg_line// / }" "$d/log"
show_log_on_fail "$before" "$d"

# The real run installs it in the same transaction.
d="$tmp/zfs"
before=$fail
build "$d" zfs-prebuilt-root zfs_fstab
rc=$(run_setup "$d" setup)
check_eq "zfs: rc" 0 "$rc"
check_true "zfs: module in the package transaction" grep -qxF "$zfs_pkg_line" "$d/commands"
show_log_on_fail "$before" "$d"

# DKMS: the same module.
d="$tmp/zfs-dkms"
before=$fail
build "$d" zfs-dkms zfs_fstab
rc=$(run_setup "$d" setup)
check_eq "zfs dkms: rc" 0 "$rc"
check_true "zfs dkms: module in the package transaction" grep -qxF "$zfs_pkg_line" "$d/commands"
show_log_on_fail "$before" "$d"

# The fresh databases have no EAC ZFS module: stop before installing anything.
zfs_module_gone() {
    zfs_fstab
    printf "error: package 'linux-cachyos-eac-zfs' was not found\n" \
        | fx_cmd 1 pacman --config "$PCONF" --dbpath "$PDB" -Si cachyos/linux-cachyos-eac-zfs
}
d="$tmp/zfs-gone"
before=$fail
build "$d" zfs-prebuilt-root zfs_module_gone
rc=$(run_setup "$d" setup)
check_eq "zfs gone: rc" 21 "$rc"
check_true "zfs gone: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "zfs gone: no boot entry" test ! -e "$d/root/boot/loader/entries/cachyos-eac.conf"
check_true "zfs gone: says why" grep -q 'ZFS is in use, but \[cachyos\] has no linux-cachyos-eac-zfs' "$d/log"
check_true "zfs gone: explains the risk" grep -q 'could leave the EAC boot unbootable' "$d/log"
show_log_on_fail "$before" "$d"

# The fresh module pins another zfs-utils than the installed one.
zfs_utils_newer() {
    zfs_fstab
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-zfs\nVersion         : 7.3.8-1\nDepends On      : linux-cachyos-eac=7.3.8-1  zfs-utils=2.4.2\n' \
        | fx_cmd 0 pacman --config "$PCONF" --dbpath "$PDB" -Si cachyos/linux-cachyos-eac-zfs
}
d="$tmp/zfs-utils"
before=$fail
build "$d" zfs-prebuilt-root zfs_utils_newer
rc=$(run_setup "$d" setup)
check_eq "zfs utils: rc" 21 "$rc"
check_true "zfs utils: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "zfs utils: names the mismatch" grep -q 'needs zfs-utils=2.4.2, but 2.4.1-1 is installed' "$d/log"
show_log_on_fail "$before" "$d"

# Only a pool shows ZFS and [cachyos] has no module: refused before any change.
d="$tmp/zfs-pool"
build "$d" zfs-pool-only zfs_fstab
snapshot "$d" > "$tmp/zfs-pool.before"
rc=$(run_setup "$d" setup)
check_eq "zfs pool only: rc" 20 "$rc"
snapshot "$d" > "$tmp/zfs-pool.after"
check_true "zfs pool only: fake root unchanged" cmp -s "$tmp/zfs-pool.before" "$tmp/zfs-pool.after"
check_true "zfs pool only: no command run" test ! -e "$d/commands"

# ZFSBootMenu, ESP not mounted: no crash, refused, and says what is possible.
d="$tmp/zfs-zbm"
before=$fail
build "$d" zfs-bootmenu
rc=$(run_setup "$d" "" --dry-run)
check_eq "zfs zbm: rc" 20 "$rc"
check_true "zfs zbm: no command run" test ! -e "$d/commands"
check_true "zfs zbm: names ZFSBootMenu" grep -q 'Booted via ZFSBootMenu' "$d/log"
check_true "zfs zbm: says what setup cannot do" grep -q 'cannot add the EAC kernel to ZFSBootMenu' "$d/log"
check_true "zfs zbm: no shell error" test -z "$(grep -E 'unbound variable|command not found|syntax error' "$d/log" || true)"
show_log_on_fail "$before" "$d"

# Update: ZFS added after setup brings the module into the same transaction.
zfs_after_setup() {
    installed_machine
    fx_dir /sys/module/zfs
    printf 'zfs-linux 2.4.1_6.18.1.arch1.1-1\nzfs-utils 2.4.1-1\n' >> "$FX_CMD/pacman_-Q.out"
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-zfs\nVersion         : 7.3.7-3\nDepends On      : linux-cachyos-eac=7.3.7-3  zfs-utils=2.4.1\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-zfs
}
d="$tmp/up-zfs"
before=$fail
build "$d" laptop-sdboot-hybrid zfs_after_setup
rc=$(run_cmd "$d" update)
check_eq "update zfs: rc" 0 "$rc"
check_eq "update zfs: module in the transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu --needed linux-cachyos-eac-zfs" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# --- 24. r8125 --------------------------------------------------------------------
r8125_fstab() {
    printf 'UUID=%s / ext4 rw 0 1\nUUID=0000-0000 /boot vfat rw,umask=0077 0 2\n' "$FX_ZERO_UUID" | fx_file /etc/fstab
    fx_file /boot/EFI/systemd/systemd-bootx64.efi "placeholder systemd-boot"
}
r8125_pkg_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-r8125"

# DKMS: the dry run names the module, the signals and the network risk.
d="$tmp/r8125-dry"
before=$fail
build "$d" r8125-dkms r8125_fstab
snapshot "$d" > "$tmp/r8125-dry.before"
rc=$(run_setup "$d" "" --dry-run)
check_eq "r8125 dry-run: rc" 0 "$rc"
snapshot "$d" > "$tmp/r8125-dry.after"
check_true "r8125 dry-run: fake root unchanged" cmp -s "$tmp/r8125-dry.before" "$tmp/r8125-dry.after"
check_true "r8125 dry-run: runs nothing" test ! -e "$d/commands"
check_true "r8125 dry-run: plan installs the module" grep -q 'install: .* linux-cachyos-eac-r8125$' "$d/log"
check_true "r8125 dry-run: r8125 notice" grep -q 'r8125: linux-cachyos-eac-r8125 is included because the out-of-tree r8125 driver is in use' "$d/log"
check_true "r8125 dry-run: names the signals" grep -q 'Detected by: packages: r8125-dkms; DKMS module r8125; r8125 kernel module loaded' "$d/log"
check_true "r8125 dry-run: network warning" grep -q 'Warning: without it the EAC boot may have no wired network' "$d/log"
check_true "r8125 dry-run: transaction shown" grep -qF "[dry-run] ${r8125_pkg_line// / }" "$d/log"
show_log_on_fail "$before" "$d"

# The real run installs it in the same transaction.
d="$tmp/r8125"
before=$fail
build "$d" r8125-dkms r8125_fstab
rc=$(run_setup "$d" setup)
check_eq "r8125: rc" 0 "$rc"
check_true "r8125: module in the package transaction" grep -qxF "$r8125_pkg_line" "$d/commands"
show_log_on_fail "$before" "$d"

# Prebuilt package: the same module.
d="$tmp/r8125-prebuilt"
before=$fail
build "$d" r8125-prebuilt r8125_fstab
rc=$(run_setup "$d" setup)
check_eq "r8125 prebuilt: rc" 0 "$rc"
check_true "r8125 prebuilt: module in the package transaction" grep -qxF "$r8125_pkg_line" "$d/commands"
show_log_on_fail "$before" "$d"

# Only the loaded module shows it: the same module.
d="$tmp/r8125-lsmod"
before=$fail
build "$d" r8125-module-only r8125_fstab
rc=$(run_setup "$d" setup)
check_eq "r8125 module only: rc" 0 "$rc"
check_true "r8125 module only: module in the package transaction" grep -qxF "$r8125_pkg_line" "$d/commands"
show_log_on_fail "$before" "$d"

# The fresh databases have no EAC r8125 module: stop before installing anything.
r8125_module_gone() {
    r8125_fstab
    printf "error: package 'linux-cachyos-eac-r8125' was not found\n" \
        | fx_cmd 1 pacman --config "$PCONF" --dbpath "$PDB" -Si cachyos/linux-cachyos-eac-r8125
}
d="$tmp/r8125-gone"
before=$fail
build "$d" r8125-dkms r8125_module_gone
rc=$(run_setup "$d" setup)
check_eq "r8125 gone: rc" 21 "$rc"
check_true "r8125 gone: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "r8125 gone: no boot entry" test ! -e "$d/root/boot/loader/entries/cachyos-eac.conf"
check_true "r8125 gone: says why" grep -q 'r8125 is in use, but \[cachyos\] has no linux-cachyos-eac-r8125' "$d/log"
check_true "r8125 gone: explains the risk" grep -q 'the EAC boot may have no wired' "$d/log"
check_true "r8125 gone: never force" grep -q 'Never force it' "$d/log"
show_log_on_fail "$before" "$d"

# check already sees no module in [cachyos]: refused before any change.
d="$tmp/r8125-missing"
build "$d" r8125-missing r8125_fstab
snapshot "$d" > "$tmp/r8125-missing.before"
rc=$(run_setup "$d" setup)
check_eq "r8125 missing: rc" 20 "$rc"
snapshot "$d" > "$tmp/r8125-missing.after"
check_true "r8125 missing: fake root unchanged" cmp -s "$tmp/r8125-missing.before" "$tmp/r8125-missing.after"
check_true "r8125 missing: no command run" test ! -e "$d/commands"

# Update: r8125 added after setup brings the module into the same transaction.
r8125_repo_fixture() {
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-r8125\nVersion         : 7.3.7-3\nDepends On      : linux-cachyos-eac=7.3.7-3\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-r8125
}
r8125_after_setup() {
    installed_machine
    fx_dir /var/lib/dkms/r8125/9.016.01
    printf 'r8125-dkms 9.016.01-1\n' >> "$FX_CMD/pacman_-Q.out"
    r8125_repo_fixture
}
d="$tmp/up-r8125"
before=$fail
build "$d" laptop-sdboot-hybrid r8125_after_setup
rc=$(run_cmd "$d" update)
check_eq "update r8125: rc" 0 "$rc"
check_eq "update r8125: module in the transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu --needed linux-cachyos-eac-r8125" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# Update: ZFS and r8125 both added after setup, one transaction.
zfs_r8125_after_setup() {
    zfs_after_setup
    fx_dir /sys/module/r8125
    r8125_repo_fixture
}
d="$tmp/up-zfs-r8125"
before=$fail
build "$d" laptop-sdboot-hybrid zfs_r8125_after_setup
rc=$(run_cmd "$d" update)
check_eq "update zfs+r8125: rc" 0 "$rc"
check_eq "update zfs+r8125: both modules in the transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu --needed linux-cachyos-eac-zfs linux-cachyos-eac-r8125" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# Update: the EAC r8125 module is gone from [cachyos]: nothing changes.
r8125_after_setup_gone() {
    installed_machine
    fx_dir /sys/module/r8125
    printf "error: package 'linux-cachyos-eac-r8125' was not found\n" \
        | fx_cmd 1 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-r8125
}
d="$tmp/up-r8125-gone"
before=$fail
build "$d" laptop-sdboot-hybrid r8125_after_setup_gone
rc=$(run_cmd "$d" update)
check_eq "update r8125 gone: rc" 21 "$rc"
check_true "update r8125 gone: no transaction" test ! -e "$d/commands"
show_log_on_fail "$before" "$d"

# --- 25. NVIDIA 580xx (Maxwell to Volta) ------------------------------------------
nv580_fstab() {
    r8125_fstab
    printf "error: package 'nvidia-580xx-utils' was not found\n" \
        | fx_cmd 1 pacman --config "$PCONF" --dbpath "$PDB" -Si extra/nvidia-580xx-utils
}
nv580_pkg_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-dkms linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx"

# The installed nvidia-580xx-utils (AUR) fits the pin: installed with the kernel.
d="$tmp/nv580"
before=$fail
build "$d" nvidia-580xx nv580_fstab
rc=$(run_setup_args "$d" setup --accept-kernels-without-nvidia)
check_eq "nv580: rc" 0 "$rc"
check_true "nv580: consent given by the flag" grep -q 'Accepted with --accept-kernels-without-nvidia' "$d/log"
check_true "nv580: module in the package transaction" grep -qxF "$nv580_pkg_line" "$d/commands"
check_true "nv580: module found in the fresh databases" grep -q 'NVIDIA 580xx: linux-cachyos-eac-nvidia-580xx 7.3.7-3 found in \[cachyos\]' "$d/log"
check_true "nv580: pin checked against the installed utils" grep -q 'linux-cachyos-eac-nvidia-580xx needs nvidia-580xx-utils=580.196.07, installed 580.196.07-1' "$d/log"
# nvidia-580xx-dkms conflicts with the EAC 580xx module (NVIDIA-MODULE):
# replaced in the same transaction, like nvidia-open-dkms on Turing.
check_true "nv580: plan names the replaced package" grep -q 'replacing nvidia-580xx-dkms in the same transaction (pacman asks; answer y)' "$d/log"
check_true "nv580: plan explains the 580xx replacement" grep -q 'NVIDIA 580xx: linux-cachyos-eac-nvidia-580xx replaces nvidia-580xx-dkms' "$d/log"
check_true "nv580: tells how to answer pacman" grep -q 'Replaced in the same transaction: nvidia-580xx-dkms' "$d/log"
check_true "nv580: check line in the plan" grep -q 'nvidia-580xx-dkms conflicts with the EAC NVIDIA module (NVIDIA-MODULE)' "$d/log"
check_true "nv580: names linux as losing the NVIDIA driver" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux$' "$d/log"
check_true "nv580: no precompiled replacement" test -z "$(grep -e '-Syu' "$d/commands" | grep -w -e nvidia-open -e nvidia-open-lts || true)"
show_log_on_fail "$before" "$d"

# Dry run: the plan and the transaction show the replacement, nothing runs.
d="$tmp/nv580-dry"
before=$fail
build "$d" nvidia-580xx nv580_fstab
rc=$(run_setup "$d" "" --dry-run)
check_eq "nv580 dry-run: rc" 0 "$rc"
check_true "nv580 dry-run: plan names the replaced package" grep -q 'replacing nvidia-580xx-dkms in the same transaction (pacman asks; answer y)' "$d/log"
check_true "nv580 dry-run: transaction ignores the replaced package" grep -qF "[dry-run] $nv580_pkg_line" "$d/log"
check_true "nv580 dry-run: no package transaction run" test -z "$(grep -e '-Syu' "$d/commands" 2>/dev/null || true)"
check_true "nv580 dry-run: names linux as losing the NVIDIA driver" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux$' "$d/log"
check_true "nv580 dry-run: says consent would be required" grep -q 'Dry run: consent would be required' "$d/log"
check_true "nv580 dry-run: names the flag" grep -q 'unless you pass --accept-kernels-without-nvidia' "$d/log"
show_log_on_fail "$before" "$d"

# The fresh databases have no EAC 580xx module: stop before installing anything.
nv580_module_gone() {
    nv580_fstab
    printf "error: package 'linux-cachyos-eac-nvidia-580xx' was not found\n" \
        | fx_cmd 1 pacman --config "$PCONF" --dbpath "$PDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
d="$tmp/nv580-gone"
before=$fail
build "$d" nvidia-580xx nv580_module_gone
rc=$(run_setup_args "$d" setup --accept-kernels-without-nvidia)
check_eq "nv580 gone: rc" 21 "$rc"
check_true "nv580 gone: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "nv580 gone: no boot entry" test ! -e "$d/root/boot/loader/entries/cachyos-eac.conf"
check_true "nv580 gone: says why" grep -q 'This NVIDIA GPU needs linux-cachyos-eac-nvidia-580xx, but \[cachyos\] has no such package' "$d/log"
check_true "nv580 gone: explains" grep -q 'the EAC kernel loads no other NVIDIA driver' "$d/log"
check_true "nv580 gone: never force" grep -q 'Never force it' "$d/log"
show_log_on_fail "$before" "$d"

# The fresh module pins another nvidia-580xx-utils than the installed one.
nv580_utils_newer() {
    nv580_fstab
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-nvidia-580xx\nVersion         : 7.3.8-1\nDepends On      : linux-cachyos-eac=7.3.8-1  nvidia-580xx-utils=580.205.01  libglvnd\n' \
        | fx_cmd 0 pacman --config "$PCONF" --dbpath "$PDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
d="$tmp/nv580-utils"
before=$fail
build "$d" nvidia-580xx nv580_utils_newer
rc=$(run_setup_args "$d" setup --accept-kernels-without-nvidia)
check_eq "nv580 utils: rc" 21 "$rc"
check_true "nv580 utils: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "nv580 utils: names the mismatch" grep -q 'needs nvidia-580xx-utils=580.205.01, but 580.196.07-1 is installed' "$d/log"
check_true "nv580 utils: says what to wait for" grep -q 'Wait until both are built for the same 580xx release' "$d/log"
show_log_on_fail "$before" "$d"

# [extra] provides nvidia-580xx-utils, newer than the pin: compared like
# nvidia-utils for nvidia-open (wait for CachyOS).
nv580_extra_ahead() {
    r8125_fstab
    printf 'Repository      : extra\nName            : nvidia-580xx-utils\nVersion         : 580.205.01-1\n' \
        | fx_cmd 0 pacman --config "$PCONF" --dbpath "$PDB" -Si extra/nvidia-580xx-utils
}
d="$tmp/nv580-extra"
before=$fail
build "$d" nvidia-580xx nv580_extra_ahead
rc=$(run_setup_args "$d" setup --accept-kernels-without-nvidia)
check_eq "nv580 extra ahead: rc" 21 "$rc"
check_true "nv580 extra ahead: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "nv580 extra ahead: names the versions" grep -q 'needs nvidia-580xx-utils=580.196.07, but \[extra\] has 580.205.01-1' "$d/log"
check_true "nv580 extra ahead: says Arch is ahead" grep -q 'Arch is ahead' "$d/log"
show_log_on_fail "$before" "$d"

# check already sees no module in [cachyos]: refused before any change.
d="$tmp/nv580-missing"
build "$d" nvidia-580xx-missing nv580_fstab
snapshot "$d" > "$tmp/nv580-missing.before"
rc=$(run_setup "$d" setup)
check_eq "nv580 missing: rc" 20 "$rc"
snapshot "$d" > "$tmp/nv580-missing.after"
check_true "nv580 missing: fake root unchanged" cmp -s "$tmp/nv580-missing.before" "$tmp/nv580-missing.after"
check_true "nv580 missing: no command run" test ! -e "$d/commands"

# Update with the EAC 580xx module installed (instead of nvidia-open).
nv580_installed() {
    installed_machine
    rm -rf "$FX_ROOT/sys/bus/pci/devices/"*
    fx_pci 0000:01:00.0 0x030000 0x10de 0x1b80
    sed -i '/nvidia-open\|nvidia-utils/d' "$FX_CMD/pacman_-Q.out"
    printf 'linux-cachyos-eac-nvidia-580xx 7.3.7-3\nnvidia-580xx-utils 580.196.07-1\n' >> "$FX_CMD/pacman_-Q.out"
    printf "error: package 'nvidia-580xx-utils' was not found\n" \
        | fx_cmd 1 pacman --config "$CONF" --dbpath "$CHECKDB" -Si extra/nvidia-580xx-utils
}
nv580_installed_ok() {
    nv580_installed
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-nvidia-580xx\nVersion         : 7.3.7-3\nDepends On      : linux-cachyos-eac=7.3.7-3  nvidia-580xx-utils=580.196.07  libglvnd\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
d="$tmp/up-nv580"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_installed_ok
rc=$(run_cmd "$d" update)
check_eq "update nv580: rc" 0 "$rc"
check_eq "update nv580: one transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu" "$(cat "$d/commands" 2>/dev/null)"
check_true "update nv580: pin checked" grep -q 'linux-cachyos-eac-nvidia-580xx needs nvidia-580xx-utils=580.196.07, installed 580.196.07-1' "$d/log"
show_log_on_fail "$before" "$d"

# Update: nvidia-580xx-dkms was installed again after setup and took the
# place of the EAC 580xx module (NVIDIA-MODULE): the module comes back and
# replaces it in the same transaction.
nv580_dkms_again() {
    installed_machine
    rm -rf "$FX_ROOT/sys/bus/pci/devices/"*
    fx_pci 0000:01:00.0 0x030000 0x10de 0x1b80
    sed -i '/nvidia-open\|nvidia-utils/d' "$FX_CMD/pacman_-Q.out"
    printf 'nvidia-580xx-dkms 580.196.07-1\nnvidia-580xx-utils 580.196.07-1\n' >> "$FX_CMD/pacman_-Q.out"
    printf 'nvidia-580xx-dkms\nnvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
    printf "error: package 'nvidia-580xx-utils' was not found\n" \
        | fx_cmd 1 pacman --config "$CONF" --dbpath "$CHECKDB" -Si extra/nvidia-580xx-utils
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-nvidia-580xx\nVersion         : 7.3.7-3\nDepends On      : linux-cachyos-eac=7.3.7-3  nvidia-580xx-utils=580.196.07  libglvnd\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
nv580_up_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-dkms linux-cachyos-eac-nvidia-580xx"
d="$tmp/up-nv580-dkms"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_dkms_again
rc=$(run_cmd "$d" --dry-run update)
check_eq "update nv580 dkms dry-run: rc" 0 "$rc"
check_true "update nv580 dkms dry-run: shows the replacement" grep -qF "[dry-run] $nv580_up_line" "$d/log"
check_true "update nv580 dkms dry-run: runs nothing" test ! -e "$d/commands"
rc=$(run_cmd "$d" update --accept-kernels-without-nvidia)
check_eq "update nv580 dkms: rc" 0 "$rc"
check_eq "update nv580 dkms: module replaces dkms in one transaction" "$nv580_up_line" "$(cat "$d/commands" 2>/dev/null)"
check_true "update nv580 dkms: tells how to answer pacman" grep -q 'Replaced in the same transaction: nvidia-580xx-dkms' "$d/log"
check_true "update nv580 dkms: pin checked" grep -q 'linux-cachyos-eac-nvidia-580xx needs nvidia-580xx-utils=580.196.07, installed 580.196.07-1' "$d/log"
show_log_on_fail "$before" "$d"

# Same, but [cachyos] has no EAC 580xx module: nothing changes.
nv580_dkms_again_gone() {
    nv580_dkms_again
    printf "error: package 'linux-cachyos-eac-nvidia-580xx' was not found\n" \
        | fx_cmd 1 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
d="$tmp/up-nv580-dkms-gone"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_dkms_again_gone
rc=$(run_cmd "$d" update --accept-kernels-without-nvidia)
check_eq "update nv580 dkms gone: rc" 21 "$rc"
check_true "update nv580 dkms gone: no transaction" test ! -e "$d/commands"
show_log_on_fail "$before" "$d"

# Update: the EAC 580xx module is gone from [cachyos]: nothing changes.
nv580_installed_gone() {
    nv580_installed
    printf "error: package 'linux-cachyos-eac-nvidia-580xx' was not found\n" \
        | fx_cmd 1 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
d="$tmp/up-nv580-gone"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_installed_gone
rc=$(run_cmd "$d" update)
check_eq "update nv580 gone: rc" 21 "$rc"
check_true "update nv580 gone: no transaction" test ! -e "$d/commands"
check_true "update nv580 gone: says why" grep -q 'This NVIDIA GPU needs linux-cachyos-eac-nvidia-580xx, but \[cachyos\] has no such package' "$d/log"
show_log_on_fail "$before" "$d"

# Update: the fresh module pins another nvidia-580xx-utils: nothing changes.
nv580_installed_utils() {
    nv580_installed
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-nvidia-580xx\nVersion         : 7.3.8-1\nDepends On      : linux-cachyos-eac=7.3.8-1  nvidia-580xx-utils=580.205.01  libglvnd\n' \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
}
d="$tmp/up-nv580-utils"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_installed_utils
rc=$(run_cmd "$d" update)
check_eq "update nv580 utils: rc" 21 "$rc"
check_true "update nv580 utils: no transaction" test ! -e "$d/commands"
check_true "update nv580 utils: names the mismatch" grep -q 'needs nvidia-580xx-utils=580.205.01, but 580.196.07-1 is installed' "$d/log"
show_log_on_fail "$before" "$d"

# --- 26. IgnorePkg block from an older eac-arch ------------------------------------
OLD_IGNORE='IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx systemd-boot-cachyos-signed cachyos-eac-signing-key'
NEW_IGNORE='IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx linux-cachyos-eac-zfs linux-cachyos-eac-r8125 systemd-boot-cachyos-signed cachyos-eac-signing-key'
old_ignore_block() {
    # /etc/pacman.conf as an older eac-arch left it.
    {
        printf '[options]\n# eac-arch: begin (EAC packages come from [cachyos] via eac-arch update)\n%s\n# eac-arch: end\n' "$OLD_IGNORE"
        printf 'Architecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n'
        printf '[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n'
    } | fx_file /etc/pacman.conf
}
ignore_ok() {
    # ignore_ok <description> <pacman.conf>: one block, with the current list,
    # and the rest of the file as before.
    check_eq "$1: one eac-arch block" 1 "$(grep -cx '# eac-arch: begin (EAC packages come from \[cachyos\] via eac-arch update)' "$2")"
    check_eq "$1: current IgnorePkg line" "$NEW_IGNORE" "$(grep '^IgnorePkg' "$2")"
    check_eq "$1: the rest is unchanged" "[options]
Architecture = auto

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist

[multilib]
Include = /etc/pacman.d/mirrorlist" "$(grep -v -e '^# eac-arch:' -e '^IgnorePkg' "$2")"
}
pacman_conf_writes() {
    # pacman_conf_writes <dir>: journal entries that wrote /etc/pacman.conf.
    grep -cP '\twrite\t/etc/pacman.conf\t' "$1/root/var/lib/eac-arch/journal" || true
}

# setup re-run after it stopped for the pins (phase 1 again): the old block
# is upgraded on the first run and left alone on the second.
old_ignore_pins_ahead() {
    old_ignore_block
    printf 'UUID=0000-0000 /boot vfat rw 0 2\n' | fx_file /etc/fstab
}
d="$tmp/ignore-rerun"
before=$fail
build "$d" laptop-sdboot-hybrid old_ignore_pins_ahead
rc=$(run_setup "$d" setup)
check_eq "ignore re-run: first rc" 21 "$rc"
ignore_ok "ignore re-run: first" "$d/root/etc/pacman.conf"
cp "$d/root/etc/pacman.conf" "$tmp/ignore-rerun.first"
rc=$(run_setup "$d" setup)
check_eq "ignore re-run: second rc" 21 "$rc"
check_true "ignore re-run: second run leaves pacman.conf as it is" cmp -s "$tmp/ignore-rerun.first" "$d/root/etc/pacman.conf"
check_eq "ignore re-run: written once" 1 "$(pacman_conf_writes "$d")"
show_log_on_fail "$before" "$d"

# A full phase 1 over the old block.
old_ignore_pins_match() {
    laptop_pins_match
    old_ignore_block
}
d="$tmp/ignore-setup"
before=$fail
build "$d" laptop-sdboot-hybrid old_ignore_pins_match
rc=$(run_setup "$d" setup)
check_eq "ignore setup: rc" 0 "$rc"
ignore_ok "ignore setup" "$d/root/etc/pacman.conf"
show_log_on_fail "$before" "$d"

# update on a machine set up by an older eac-arch upgrades the block once.
old_ignore_installed() {
    installed_machine
    old_ignore_block
}
d="$tmp/ignore-update"
before=$fail
build "$d" laptop-sdboot-hybrid old_ignore_installed
cp "$d/root/etc/pacman.conf" "$tmp/ignore-update.orig"
rc=$(run_cmd "$d" --dry-run update)
check_eq "ignore update dry-run: rc" 0 "$rc"
check_true "ignore update dry-run: pacman.conf unchanged" cmp -s "$tmp/ignore-update.orig" "$d/root/etc/pacman.conf"
check_true "ignore update dry-run: shows the new line" grep -qF "+$NEW_IGNORE" "$d/log"
rc=$(run_cmd "$d" update)
check_eq "ignore update: rc" 0 "$rc"
check_true "ignore update: says so" grep -q 'updating the eac-arch IgnorePkg block in /etc/pacman.conf' "$d/log"
ignore_ok "ignore update" "$d/root/etc/pacman.conf"
cp "$d/root/etc/pacman.conf" "$tmp/ignore-update.first"
rc=$(run_cmd "$d" update)
check_eq "ignore update again: rc" 0 "$rc"
check_true "ignore update again: pacman.conf as it is" cmp -s "$tmp/ignore-update.first" "$d/root/etc/pacman.conf"
check_true "ignore update again: nothing to say" test -z "$(grep 'IgnorePkg block' "$d/log" || true)"
check_eq "ignore update: written once" 1 "$(pacman_conf_writes "$d")"
show_log_on_fail "$before" "$d"

# update that stops for the pins (exit code 21) leaves the old block alone.
old_ignore_pins_behind() {
    pins_behind
    old_ignore_block
}
d="$tmp/ignore-update-wait"
before=$fail
build "$d" laptop-sdboot-hybrid old_ignore_pins_behind
cp "$d/root/etc/pacman.conf" "$tmp/ignore-update-wait.orig"
rc=$(run_cmd "$d" update)
check_eq "ignore update wait: rc" 21 "$rc"
check_true "ignore update wait: pacman.conf unchanged" cmp -s "$tmp/ignore-update-wait.orig" "$d/root/etc/pacman.conf"
check_eq "ignore update wait: not written" 0 "$(pacman_conf_writes "$d")"
show_log_on_fail "$before" "$d"

# update never adds a block that is not there.
d="$tmp/ignore-none"
before=$fail
build "$d" laptop-sdboot-hybrid installed_machine
cp "$d/root/etc/pacman.conf" "$tmp/ignore-none.orig"
rc=$(run_cmd "$d" update)
check_eq "ignore none: rc" 0 "$rc"
check_true "ignore none: pacman.conf unchanged" cmp -s "$tmp/ignore-none.orig" "$d/root/etc/pacman.conf"
show_log_on_fail "$before" "$d"

# --- 27. Consent: kernels that lose their NVIDIA driver -----------------------------
ACCEPT=--accept-kernels-without-nvidia
run_cmd_in() {
    # run_cmd_in <dir> <stdin text> <command> [args...]: like run_cmd, with
    # input. INTERACTIVE=1 simulates a terminal.
    local dir=$1 input=$2 rc=0
    shift 2
    printf '%s\n' "$input" | EAC_ARCH_SYSROOT="$dir/root" EAC_ARCH_FIXTURES="$dir/cmd" \
        EAC_ARCH_UID="$(cat "$dir/uid")" EAC_ARCH_CMD_LOG="$dir/commands" NO_COLOR=1 \
        EAC_ARCH_INTERACTIVE="${INTERACTIVE:-}" "$bin" "$@" > "$dir/log" 2>&1 || rc=$?
    printf '%s' "$rc"
}
unchanged() {
    # unchanged <description> <dir> <snapshot before>: nothing was changed.
    snapshot "$2" > "$3.after"
    check_true "$1: fake root unchanged" cmp -s "$3" "$3.after"
    check_true "$1: no command run" test ! -e "$2/commands"
}

# Setup, no terminal, no flag: stop before changing anything (exit code 7).
d="$tmp/consent-batch"
before=$fail
build "$d" nvidia-580xx nv580_fstab
snapshot "$d" > "$tmp/consent-batch.before"
rc=$(run_setup "$d" setup)
check_eq "consent batch: rc" 7 "$rc"
unchanged "consent batch" "$d" "$tmp/consent-batch.before"
check_true "consent batch: names linux" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux$' "$d/log"
check_true "consent batch: says why it stops" grep -q 'setup needs your consent for this and there is no terminal to ask; nothing was changed' "$d/log"
check_true "consent batch: names the flag" grep -qF "sudo eac-arch setup $ACCEPT" "$d/log"
check_true "consent batch: never asked for phase 1" test -z "$(grep 'Run phase 1 now' "$d/log" || true)"
show_log_on_fail "$before" "$d"

# Both Arch kernels are named (no precompiled 580xx module for either).
d="$tmp/consent-lts"
before=$fail
build "$d" nvidia-580xx-lts nv580_fstab
rc=$(run_setup "$d" setup)
check_eq "consent lts: rc" 7 "$rc"
check_true "consent lts: names both kernels" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux, linux-lts$' "$d/log"
check_true "consent lts: no command run" test ! -e "$d/commands"
show_log_on_fail "$before" "$d"

# Terminal, answer no (the default): declined, nothing changed.
d="$tmp/consent-no"
before=$fail
build "$d" nvidia-580xx nv580_fstab
snapshot "$d" > "$tmp/consent-no.before"
rc=$(INTERACTIVE=1 run_setup_args "$d" "")
check_eq "consent no (empty answer): rc" 4 "$rc"
rc=$(INTERACTIVE=1 run_setup_args "$d" no)
check_eq "consent no: rc" 4 "$rc"
unchanged "consent no" "$d" "$tmp/consent-no.before"
check_true "consent no: asks, naming the kernel" grep -qF "Leave linux without the NVIDIA driver? [type 'accept' to continue]" "$d/log"
check_true "consent no: says nothing changed" grep -q 'Nothing was changed' "$d/log"
check_true "consent no: never asked for phase 1" test -z "$(grep 'Run phase 1 now' "$d/log" || true)"
show_log_on_fail "$before" "$d"

# Terminal, consent given, phase 1 declined: still nothing changed.
d="$tmp/consent-yes-decline"
before=$fail
build "$d" nvidia-580xx nv580_fstab
snapshot "$d" > "$tmp/consent-yes-decline.before"
rc=$(INTERACTIVE=1 run_setup_args "$d" $'accept\nno')
check_eq "consent yes, phase 1 no: rc" 4 "$rc"
unchanged "consent yes, phase 1 no" "$d" "$tmp/consent-yes-decline.before"
show_log_on_fail "$before" "$d"

# Terminal, consent given: phase 1 runs and replaces nvidia-580xx-dkms.
d="$tmp/consent-yes"
before=$fail
build "$d" nvidia-580xx nv580_fstab
rc=$(INTERACTIVE=1 run_setup_args "$d" $'accept\nsetup')
check_eq "consent yes: rc" 0 "$rc"
check_true "consent yes: module replaces dkms in the transaction" grep -qxF "$nv580_pkg_line" "$d/commands"
check_true "consent yes: asked" grep -qF "Leave linux without the NVIDIA driver?" "$d/log"
show_log_on_fail "$before" "$d"

# The flag needs no terminal; in a terminal it skips the question too.
d="$tmp/consent-flag-tty"
before=$fail
build "$d" nvidia-580xx nv580_fstab
rc=$(INTERACTIVE=1 run_setup_args "$d" setup "$ACCEPT")
check_eq "consent flag in a terminal: rc" 0 "$rc"
check_true "consent flag in a terminal: not asked" test -z "$(grep 'Leave linux without' "$d/log" || true)"
check_true "consent flag in a terminal: transaction" grep -qxF "$nv580_pkg_line" "$d/commands"
show_log_on_fail "$before" "$d"

# Dry run with the flag: accepted, no "would be required".
d="$tmp/consent-dry-flag"
before=$fail
build "$d" nvidia-580xx nv580_fstab
rc=$(run_setup_args "$d" "" --dry-run "$ACCEPT")
check_eq "consent dry-run flag: rc" 0 "$rc"
check_true "consent dry-run flag: accepted" grep -q "Accepted with $ACCEPT" "$d/log"
check_true "consent dry-run flag: not 'would be required'" test -z "$(grep 'consent would be required' "$d/log" || true)"
check_true "consent dry-run flag: no package transaction run" test -z "$(grep -e '-Syu' "$d/commands" 2>/dev/null || true)"
show_log_on_fail "$before" "$d"

# nvidia-580xx-open-dkms on Maxwell to Volta: replaced like nvidia-580xx-dkms,
# with the same consent.
nv580_open_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-open-dkms linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx"
d="$tmp/nv580-open"
before=$fail
build "$d" nvidia-580xx-open-dkms nv580_fstab
rc=$(run_setup "$d" setup)
check_eq "nv580 open-dkms batch: rc" 7 "$rc"
check_true "nv580 open-dkms batch: no command run" test ! -e "$d/commands"
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "nv580 open-dkms: rc" 0 "$rc"
check_true "nv580 open-dkms: module replaces it in the transaction" grep -qxF "$nv580_open_line" "$d/commands"
check_true "nv580 open-dkms: plan names the replaced package" grep -q 'replacing nvidia-580xx-open-dkms in the same transaction (pacman asks; answer y)' "$d/log"
check_true "nv580 open-dkms: plan explains it" grep -q 'NVIDIA 580xx: linux-cachyos-eac-nvidia-580xx replaces nvidia-580xx-open-dkms' "$d/log"
check_true "nv580 open-dkms: check line in the plan" grep -q 'nvidia-580xx-open-dkms conflicts with the EAC NVIDIA module (NVIDIA-MODULE)' "$d/log"
show_log_on_fail "$before" "$d"

# Turing with nvidia-580xx-dkms (and linux-zen): replaced like
# nvidia-open-dkms, with the 580xx user space; linux-zen needs consent.
tu580_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-dkms --ignore nvidia-580xx-utils --ignore lib32-nvidia-580xx-utils linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open nvidia-utils lib32-nvidia-utils nvidia-open"
d="$tmp/tu580"
before=$fail
build "$d" turing-580xx-dkms r8125_fstab
snapshot "$d" > "$tmp/tu580.before"
rc=$(run_setup "$d" setup)
check_eq "turing 580xx batch: rc" 7 "$rc"
unchanged "turing 580xx batch" "$d" "$tmp/tu580.before"
check_true "turing 580xx batch: names linux-zen only" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux-zen$' "$d/log"
check_true "turing 580xx batch: no untested warning" test -z "$(grep -i 'untested' "$d/log" || true)"
rc=$(INTERACTIVE=1 run_setup_args "$d" $'accept\nsetup')
check_eq "turing 580xx: rc" 0 "$rc"
check_true "turing 580xx: replaced in one transaction" grep -qxF "$tu580_line" "$d/commands"
check_true "turing 580xx: plan names the replaced packages" grep -q 'replacing nvidia-580xx-dkms nvidia-580xx-utils lib32-nvidia-580xx-utils in the same transaction (pacman asks; answer y)' "$d/log"
check_true "turing 580xx: plan explains the branch switch" grep -q 'NVIDIA 580xx on Turing or newer: linux-cachyos-eac-nvidia-open is built for the current' "$d/log"
check_true "turing 580xx: nvidia-utils pin checked" grep -q 'linux-cachyos-eac-nvidia-open needs nvidia-utils=620.85.02, \[extra\] has 620.85.02-1' "$d/log"
check_true "turing 580xx: no 580xx module" test -z "$(grep -e '-Syu' "$d/commands" | grep -e 'eac-nvidia-580xx' || true)"
check_eq "turing 580xx: undo removes only the EAC packages, not the new user space" \
    'pacman\ -Rns\ linux-cachyos-eac\ systemd-boot-cachyos-signed\ cachyos-eac-signing-key\ sbctl\ sbsigntools\ tpm2-tools\ linux-cachyos-eac-nvidia-open' \
    "$(grep -P '\trun\tpacman\\ -Rns' "$d/root/var/lib/eac-arch/journal" | cut -f4)"
show_log_on_fail "$before" "$d"

# Turing with nvidia-580xx-open-dkms, only linux: replaced, no consent needed.
tu580o_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-open-dkms --ignore nvidia-580xx-utils linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open nvidia-utils nvidia-open"
d="$tmp/tu580-open"
before=$fail
build "$d" turing-580xx-open-dkms r8125_fstab
rc=$(run_setup "$d" setup)
check_eq "turing 580xx open-dkms: rc" 0 "$rc"
check_true "turing 580xx open-dkms: replaced in one transaction" grep -qxF "$tu580o_line" "$d/commands"
check_true "turing 580xx open-dkms: no consent asked" test -z "$(grep -e 'ASK!' -e 'Leave ' "$d/log" || true)"
show_log_on_fail "$before" "$d"

# Turing with nvidia-open-dkms and linux-zen: the same consent rule.
tuzen_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-open-dkms linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-open nvidia-open"
d="$tmp/tu-zen"
before=$fail
build "$d" turing-open-dkms-zen r8125_fstab
rc=$(run_setup "$d" setup)
check_eq "turing open-dkms zen batch: rc" 7 "$rc"
check_true "turing open-dkms zen batch: no command run" test ! -e "$d/commands"
check_true "turing open-dkms zen batch: names linux-zen" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux-zen$' "$d/log"
rc=$(run_setup "$d" "" --dry-run)
check_eq "turing open-dkms zen dry-run: rc" 0 "$rc"
check_true "turing open-dkms zen dry-run: says consent would be required" grep -q 'Dry run: consent would be required' "$d/log"
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "turing open-dkms zen: rc" 0 "$rc"
check_true "turing open-dkms zen: replaced in one transaction" grep -qxF "$tuzen_line" "$d/commands"
show_log_on_fail "$before" "$d"

# Update: nvidia-580xx-dkms installed again. No terminal, no flag: stop.
d="$tmp/up-consent-batch"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_dkms_again
snapshot "$d" > "$tmp/up-consent-batch.before"
rc=$(run_cmd "$d" update)
check_eq "update consent batch: rc" 7 "$rc"
unchanged "update consent batch" "$d" "$tmp/up-consent-batch.before"
check_true "update consent batch: names linux" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux$' "$d/log"
check_true "update consent batch: names the flag" grep -qF "sudo eac-arch update $ACCEPT" "$d/log"
rc=$(run_cmd "$d" --dry-run update)
check_eq "update consent dry-run: rc" 0 "$rc"
check_true "update consent dry-run: says consent would be required" grep -q 'Dry run: consent would be required' "$d/log"
check_true "update consent dry-run: shows the replacement" grep -qF "[dry-run] $nv580_up_line" "$d/log"
show_log_on_fail "$before" "$d"

# Update in a terminal: no declines, accept runs the transaction.
d="$tmp/up-consent-tty"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_dkms_again
snapshot "$d" > "$tmp/up-consent-tty.before"
rc=$(INTERACTIVE=1 run_cmd_in "$d" no update)
check_eq "update consent no: rc" 4 "$rc"
unchanged "update consent no" "$d" "$tmp/up-consent-tty.before"
check_true "update consent no: asks, naming the kernel" grep -qF "Leave linux without the NVIDIA driver? [type 'accept' to continue]" "$d/log"
rc=$(INTERACTIVE=1 run_cmd_in "$d" accept update)
check_eq "update consent yes: rc" 0 "$rc"
check_eq "update consent yes: one transaction" "$nv580_up_line" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# Update: nvidia-580xx-open-dkms installed again: replaced the same way.
nv580_open_dkms_again() {
    nv580_dkms_again
    sed -i 's/^nvidia-580xx-dkms /nvidia-580xx-open-dkms /' "$FX_CMD/pacman_-Q.out"
    printf 'nvidia-580xx-open-dkms\nnvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
}
d="$tmp/up-nv580-open"
before=$fail
build "$d" laptop-sdboot-hybrid nv580_open_dkms_again
rc=$(run_cmd "$d" update)
check_eq "update nv580 open-dkms batch: rc" 7 "$rc"
check_true "update nv580 open-dkms batch: no transaction" test ! -e "$d/commands"
rc=$(run_cmd "$d" update "$ACCEPT")
check_eq "update nv580 open-dkms: rc" 0 "$rc"
check_eq "update nv580 open-dkms: module replaces it in one transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-open-dkms linux-cachyos-eac-nvidia-580xx" "$(cat "$d/commands" 2>/dev/null)"
check_true "update nv580 open-dkms: tells how to answer pacman" grep -q 'Replaced in the same transaction: nvidia-580xx-open-dkms' "$d/log"
show_log_on_fail "$before" "$d"

# An eac-arch block without its end marker (edited by hand): stripping it
# would drop every line after the begin marker, the repositories included.
# update and setup refuse and change nothing.
unterminated_block() {
    {
        printf '[options]\n# eac-arch: begin (EAC packages come from [cachyos] via eac-arch update)\n%s\n' "$OLD_IGNORE"
        printf 'Architecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n'
        printf '[extra]\nInclude = /etc/pacman.d/mirrorlist\n'
    } | fx_file /etc/pacman.conf
}
unterminated_installed() {
    installed_machine
    unterminated_block
}
d="$tmp/ignore-unterminated-update"
before=$fail
build "$d" laptop-sdboot-hybrid unterminated_installed
snapshot "$d" > "$tmp/ignore-unterminated-update.before"
rc=$(run_cmd "$d" update)
check_eq "unterminated block update: rc" 1 "$rc"
unchanged "unterminated block update" "$d" "$tmp/ignore-unterminated-update.before"
check_true "unterminated block update: says why" grep -qF 'eac-arch block without its end marker' "$d/log"
show_log_on_fail "$before" "$d"

unterminated_fresh() {
    laptop_pins_match
    unterminated_block
}
d="$tmp/ignore-unterminated-setup"
before=$fail
build "$d" laptop-sdboot-hybrid unterminated_fresh
snapshot "$d" > "$tmp/ignore-unterminated-setup.before"
rc=$(run_setup "$d" setup)
check_eq "unterminated block setup: rc" 20 "$rc"
unchanged "unterminated block setup" "$d" "$tmp/ignore-unterminated-setup.before"
show_log_on_fail "$before" "$d"

# Turing, nvidia-open-dkms, an AUR kernel known only from its module tree:
# setup asks for it too.
d="$tmp/turing-xanmod"
before=$fail
build "$d" turing-open-dkms-xanmod r8125_fstab
rc=$(run_setup "$d" setup)
check_eq "turing open-dkms xanmod batch: rc" 7 "$rc"
check_true "turing open-dkms xanmod batch: no command run" test ! -e "$d/commands"
check_true "turing open-dkms xanmod batch: names linux-xanmod" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux-xanmod$' "$d/log"
show_log_on_fail "$before" "$d"

# --- 28. Packages installed from [cachyos] -----------------------------------------
REC=/var/lib/eac-arch/cachyos-packages
NV580_USER="lib32-nvidia-580xx-utils lib32-opencl-nvidia-580xx nvidia-580xx-utils opencl-nvidia-580xx"
nv580_user_lines() { tr ' ' '\n' <<< "$NV580_USER"; }
# Maxwell to Volta without any NVIDIA package: the EAC 580xx module pulls
# nvidia-580xx-utils and its dependencies from [cachyos]. `pacman -Qqm`
# stands for the state after the transaction (fixtures cannot change in
# between): they are foreign to /etc/pacman.conf, and were not installed
# before (`pacman -Q`).
nv580_pull() {
    nv580_fstab
    fx_zfs_pacman_q
    nv580_user_lines | fx_cmd 0 pacman -Qqm
    old_ignore_block
}
d="$tmp/rec-setup"
before=$fail
build "$d" nvidia-580xx nv580_pull
rc=$(run_setup "$d" setup)
check_eq "record setup: rc" 0 "$rc"
check_eq "record setup: the [cachyos] packages are recorded" "$NV580_USER" \
    "$(grep -v '^#' "$d/root$REC" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
check_eq "record setup: root only" 600 "$(stat -c %a "$d/root$REC" 2>/dev/null)"
check_true "record setup: says so" grep -q 'Installed from \[cachyos\] with the EAC packages: lib32-nvidia-580xx-utils' "$d/log"
check_eq "record setup: AUR helpers leave them alone (IgnorePkg)" \
    "IgnorePkg = linux-cachyos-eac linux-cachyos-eac-nvidia-open linux-cachyos-eac-nvidia-580xx linux-cachyos-eac-zfs linux-cachyos-eac-r8125 systemd-boot-cachyos-signed cachyos-eac-signing-key $NV580_USER" \
    "$(grep '^IgnorePkg' "$d/root/etc/pacman.conf")"
show_log_on_fail "$before" "$d"

# Rollback removes them with the EAC packages, in the same transaction.
(
    FX_CMD=$d/cmd
    for p in $NV580_USER; do
        printf '%s 580.196.07-2\n' "$p" >> "$FX_CMD/pacman_-Q.out"
    done
)
: > "$d/commands"
before=$fail
rc=$(run_rollback "$d" rollback)
check_eq "record rollback: rc" 0 "$rc"
check_eq "record rollback: removed with the EAC packages" \
    "pacman -Rns linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx $NV580_USER" \
    "$(grep '^pacman -Rns' "$d/commands")"
check_true "record rollback: plan shows it" grep -qF "run: pacman -Rns linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx $NV580_USER" "$d/log"
check_true "record rollback: record removed" test ! -e "$d/root$REC"
show_log_on_fail "$before" "$d"

# Update after such a setup: [cachyos] has a new module and the matching
# nvidia-580xx-utils. They are upgraded together, not blocked by IgnorePkg.
nv580_cachyos_machine() {
    # nv580_cachyos_machine <installed nvidia-580xx-utils> <validated by>
    installed_machine
    rm -rf "$FX_ROOT/sys/bus/pci/devices/"*
    fx_pci 0000:01:00.0 0x030000 0x10de 0x1b80
    sed -i '/nvidia-open\|nvidia-utils/d' "$FX_CMD/pacman_-Q.out"
    printf 'linux-cachyos-eac-nvidia-580xx 7.3.7-3\n' >> "$FX_CMD/pacman_-Q.out"
    for p in $NV580_USER; do
        printf '%s %s\n' "$p" "$1" >> "$FX_CMD/pacman_-Q.out"
        fx_qi "$p" "$2" "$FX_CACHYOS_PACKAGER"
    done
    nv580_user_lines | fx_cmd 0 pacman -Qqm
    printf "error: package 'nvidia-580xx-utils' was not found\n" \
        | fx_cmd 1 pacman --config "$CONF" --dbpath "$CHECKDB" -Si extra/nvidia-580xx-utils
}
nv580_cachyos_repo() {
    # nv580_cachyos_repo <module version> <utils pin> <[cachyos] utils version>
    local deps
    printf 'Repository      : cachyos\nName            : linux-cachyos-eac-nvidia-580xx\nVersion         : %s\nDepends On      : linux-cachyos-eac=7.3.7-3  nvidia-580xx-utils=%s  libglvnd\n' "$1" "$2" \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/linux-cachyos-eac-nvidia-580xx
    # Dependencies as in cachyos.db (2026-12-07).
    for p in $NV580_USER; do
        deps=None
        if [ "$p" = nvidia-580xx-utils ]; then
            deps="libglvnd  opencl-nvidia-580xx=${2%-*}  lib32-nvidia-580xx-utils=${2%-*}  lib32-opencl-nvidia-580xx=${2%-*}"
        fi
        printf 'Repository      : cachyos\nName            : %s\nVersion         : %s\nDepends On      : %s\nPackager        : %s\n' "$p" "$3" "$deps" "$FX_CACHYOS_PACKAGER" \
            | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si "cachyos/$p"
    done
}
rec_recorded() {
    nv580_cachyos_machine 580.196.07-2 Signature
    nv580_cachyos_repo 7.3.8-1 580.205.01 580.205.01-1
    { printf '# header\n'; nv580_user_lines; } | fx_file "$REC"
}
d="$tmp/rec-update"
before=$fail
build "$d" laptop-sdboot-hybrid rec_recorded
rc=$(run_cmd "$d" update)
check_eq "record update: rc" 0 "$rc"
check_eq "record update: one transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu" "$(cat "$d/commands" 2>/dev/null)"
check_true "record update: pin checked against [cachyos]" grep -q 'linux-cachyos-eac-nvidia-580xx needs nvidia-580xx-utils=580.205.01, \[cachyos\] has 580.205.01-1' "$d/log"
check_true "record update: not ignored in the eac-arch config" test -z "$(grep -e '^IgnorePkg.*nvidia-580xx' "$d/root/etc/eac-arch/pacman.conf" || true)"
show_log_on_fail "$before" "$d"

# [cachyos] has the new module, but not yet the nvidia-580xx-utils it pins.
rec_cachyos_behind() {
    nv580_cachyos_machine 580.196.07-2 Signature
    nv580_cachyos_repo 7.3.8-1 580.205.01 580.196.07-2
    nv580_user_lines | fx_file "$REC"
}
d="$tmp/rec-update-behind"
before=$fail
build "$d" laptop-sdboot-hybrid rec_cachyos_behind
rc=$(run_cmd "$d" update)
check_eq "record update behind: rc" 21 "$rc"
check_true "record update behind: no transaction" test ! -e "$d/commands"
check_true "record update behind: says to wait for [cachyos]" grep -q 'has not rebuilt nvidia-580xx-utils' "$d/log"
show_log_on_fail "$before" "$d"

# Set up by an older eac-arch (no record), versions still equal: inferred
# from the evidence (signed, [cachyos] packager, [cachyos] version), recorded.
rec_legacy_same() {
    nv580_cachyos_machine 580.196.07-2 Signature
    nv580_cachyos_repo 7.3.7-3 580.196.07 580.196.07-2
}
d="$tmp/rec-legacy"
before=$fail
build "$d" laptop-sdboot-hybrid rec_legacy_same
rc=$(run_cmd "$d" update)
check_eq "record legacy: rc" 0 "$rc"
check_eq "record legacy: inferred and recorded" "$NV580_USER" \
    "$(grep -v '^#' "$d/root$REC" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
check_eq "record legacy: root only" 600 "$(stat -c %a "$d/root$REC" 2>/dev/null)"
check_true "record legacy: not ignored in the eac-arch config" test -z "$(grep -e '^IgnorePkg.*nvidia-580xx' "$d/root/etc/eac-arch/pacman.conf" || true)"
show_log_on_fail "$before" "$d"

# No record, [cachyos] already moved on: not inferred (version differs);
# update stops and says how to record them. Nothing changes.
rec_legacy_moved() {
    nv580_cachyos_machine 580.196.07-2 Signature
    nv580_cachyos_repo 7.3.8-1 580.205.01 580.205.01-1
}
d="$tmp/rec-legacy-moved"
before=$fail
build "$d" laptop-sdboot-hybrid rec_legacy_moved
rc=$(run_cmd "$d" update)
check_eq "record legacy moved: rc" 21 "$rc"
check_true "record legacy moved: no transaction" test ! -e "$d/commands"
check_true "record legacy moved: no record written" test ! -e "$d/root$REC"
check_true "record legacy moved: says how to record them" grep -qF "printf '%s\n' $NV580_USER | sudo tee -a $REC" "$d/log"
show_log_on_fail "$before" "$d"

# No record, built from the AUR (Validated By: None): never inferred, never
# upgraded from [cachyos].
rec_legacy_aur() {
    nv580_cachyos_machine 580.196.07-2 None
    nv580_cachyos_repo 7.3.8-1 580.205.01 580.205.01-1
}
d="$tmp/rec-legacy-aur"
before=$fail
build "$d" laptop-sdboot-hybrid rec_legacy_aur
rc=$(run_cmd "$d" update)
check_eq "record legacy aur: rc" 21 "$rc"
check_true "record legacy aur: no transaction" test ! -e "$d/commands"
check_true "record legacy aur: the AUR message" grep -q 'Your nvidia-580xx-utils (AUR)' "$d/log"
check_true "record legacy aur: no record hint" test -z "$(grep 'sudo tee' "$d/log" || true)"
check_true "record legacy aur: no record written" test ! -e "$d/root$REC"
show_log_on_fail "$before" "$d"

# --- 29. Maxwell to Volta on the current NVIDIA branch: refused ---------------------
d="$tmp/mv-current"
before=$fail
build "$d" maxwell-current-dkms nv580_fstab
snapshot "$d" > "$tmp/mv-current.before"
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "maxwell current branch: rc" 20 "$rc"
unchanged "maxwell current branch" "$d" "$tmp/mv-current.before"
check_true "maxwell current branch: names the packages" grep -q 'Current NVIDIA driver branch on a Maxwell to Volta GPU: nvidia-utils nvidia-dkms' "$d/log"
check_true "maxwell current branch: says what to do" grep -q 'Switch to the 580xx branch first' "$d/log"
show_log_on_fail "$before" "$d"

d="$tmp/mv-current-open"
before=$fail
build "$d" maxwell-current-open nv580_fstab
snapshot "$d" > "$tmp/mv-current-open.before"
rc=$(run_setup "$d" setup)
check_eq "maxwell current open: rc" 20 "$rc"
unchanged "maxwell current open" "$d" "$tmp/mv-current-open.before"
show_log_on_fail "$before" "$d"

# After setup, nvidia-utils and nvidia-open were installed on the Pascal
# machine (the EAC 580xx module and nvidia-580xx-utils went away with it):
# update refuses instead of a transaction that cannot work.
mv_current_installed() {
    nv580_installed_ok
    rm -rf "$FX_ROOT/sys/bus/pci/devices/"*
    fx_pci 0000:01:00.0 0x030000 0x10de 0x1b80
    sed -i '/580xx/d' "$FX_CMD/pacman_-Q.out"
    printf 'nvidia-open 620.85.02-2\nnvidia-utils 620.85.02-1\n' >> "$FX_CMD/pacman_-Q.out"
}
d="$tmp/up-mv-current"
before=$fail
build "$d" laptop-sdboot-hybrid mv_current_installed
snapshot "$d" > "$tmp/up-mv-current.before"
rc=$(run_cmd "$d" update "$ACCEPT")
check_eq "update maxwell current branch: rc" 20 "$rc"
unchanged "update maxwell current branch" "$d" "$tmp/up-mv-current.before"
check_true "update maxwell current branch: says why" grep -q 'Current NVIDIA driver branch on a Maxwell to Volta GPU: nvidia-utils nvidia-open' "$d/log"
show_log_on_fail "$before" "$d"

# --- 30. Update: nvidia-open-dkms installed again on Turing and newer -------------
# It took the place of linux-cachyos-eac-nvidia-open (NVIDIA-MODULE). update
# brings the module back and replaces it in the same transaction, like setup.
tu_dkms_again() {
    installed_machine
    sed -i '/^linux-cachyos-eac-nvidia-open \|^nvidia-open /d' "$FX_CMD/pacman_-Q.out"
    printf 'dkms 3.4.5-1\nnvidia-open-dkms 620.85.02-1\n' >> "$FX_CMD/pacman_-Q.out"
}
tu_up_line="pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-open-dkms linux-cachyos-eac-nvidia-open nvidia-open"
d="$tmp/up-tu-dkms"
before=$fail
build "$d" laptop-sdboot-hybrid tu_dkms_again
rc=$(run_cmd "$d" --dry-run update)
check_eq "update turing dkms dry-run: rc" 0 "$rc"
check_true "update turing dkms dry-run: shows the replacement" grep -qF "[dry-run] $tu_up_line" "$d/log"
check_true "update turing dkms dry-run: runs nothing" test ! -e "$d/commands"
rc=$(run_cmd "$d" update)
check_eq "update turing dkms: rc" 0 "$rc"
check_eq "update turing dkms: module replaces dkms in one transaction" "$tu_up_line" "$(cat "$d/commands" 2>/dev/null)"
check_true "update turing dkms: tells how to answer pacman" grep -q 'Replaced in the same transaction: nvidia-open-dkms' "$d/log"
check_true "update turing dkms: nvidia-utils pin checked" grep -q 'linux-cachyos-eac-nvidia-open needs nvidia-utils=620.85.02' "$d/log"
check_true "update turing dkms: no consent needed (linux gets nvidia-open)" test -z "$(grep -e 'ASK!' "$d/log" || true)"
show_log_on_fail "$before" "$d"

# With linux-zen too: the same consent as setup.
tu_dkms_again_zen() {
    tu_dkms_again
    printf 'linux-zen 6.18.1.zen1-1\n' >> "$FX_CMD/pacman_-Q.out"
}
d="$tmp/up-tu-dkms-zen"
before=$fail
build "$d" laptop-sdboot-hybrid tu_dkms_again_zen
snapshot "$d" > "$tmp/up-tu-dkms-zen.before"
rc=$(run_cmd "$d" update)
check_eq "update turing dkms zen batch: rc" 7 "$rc"
unchanged "update turing dkms zen batch" "$d" "$tmp/up-tu-dkms-zen.before"
check_true "update turing dkms zen batch: names linux-zen" grep -q '\[ASK!\] These kernels lose their NVIDIA driver: linux-zen$' "$d/log"
rc=$(run_cmd "$d" update "$ACCEPT")
check_eq "update turing dkms zen: rc" 0 "$rc"
check_eq "update turing dkms zen: one transaction" "$tu_up_line" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# nvidia-580xx-dkms installed again on Turing: the 580xx user space is swapped
# back to the current branch, as in setup.
tu_580xx_again() {
    installed_machine
    sed -i '/^linux-cachyos-eac-nvidia-open \|^nvidia-open \|^nvidia-utils /d' "$FX_CMD/pacman_-Q.out"
    printf 'dkms 3.4.5-1\nnvidia-580xx-dkms 580.196.07-1\nnvidia-580xx-utils 580.196.07-1\n' >> "$FX_CMD/pacman_-Q.out"
    printf 'nvidia-580xx-dkms\nnvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqm
}
d="$tmp/up-tu-580xx"
before=$fail
build "$d" laptop-sdboot-hybrid tu_580xx_again
rc=$(run_cmd "$d" update)
check_eq "update turing 580xx: rc" 0 "$rc"
check_eq "update turing 580xx: swapped in one transaction" "pacman --config /etc/eac-arch/pacman.conf -Syu --needed --ignore nvidia-580xx-dkms --ignore nvidia-580xx-utils linux-cachyos-eac-nvidia-open nvidia-utils nvidia-open" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# The module and the open modules are installed: nothing is added.
d="$tmp/up-tu-plain"
before=$fail
build "$d" laptop-sdboot-hybrid installed_machine
rc=$(run_cmd "$d" update)
check_eq "update turing plain: rc" 0 "$rc"
check_eq "update turing plain: plain upgrade" "pacman --config /etc/eac-arch/pacman.conf -Syu" "$(cat "$d/commands" 2>/dev/null)"
show_log_on_fail "$before" "$d"

# --- 31. Rollback keeps the NVIDIA user space from before setup -------------------
# Pascal with nvidia-580xx-dkms and nvidia-580xx-utils, the latter installed
# as its dependency. setup replaces the DKMS package; without care, rollback's
# pacman -Rns of the EAC 580xx module would take nvidia-580xx-utils with it.
nv580_utils_dep() {
    nv580_fstab
    printf 'nvidia-580xx-utils\n' | fx_cmd 0 pacman -Qqd
}
d="$tmp/rb-keep"
before=$fail
build "$d" nvidia-580xx nv580_utils_dep
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "rollback keep: setup rc" 0 "$rc"
check_eq "rollback keep: kept user space marked explicit before the transaction" "pacman -D --asexplicit nvidia-580xx-utils
$nv580_pkg_line" "$(grep -e '^pacman -D' -e '-Syu' "$d/commands")"
check_true "rollback keep: says so" grep -q 'Keeping your NVIDIA user space (nvidia-580xx-utils)' "$d/log"
: > "$d/commands"
rc=$(run_rollback "$d" rollback)
check_eq "rollback keep: rc" 0 "$rc"
check_eq "rollback keep: EAC packages removed, then the install reason restored" "pacman -Rns linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx
pacman -D --asdeps nvidia-580xx-utils" "$(grep '^pacman ' "$d/commands")"
check_true "rollback keep: nvidia-580xx-utils not removed" test -z "$(grep -e '-Rns.*nvidia-580xx-utils' "$d/commands" || true)"
check_true "rollback keep: names the replaced package to reinstall" grep -q 'setup replaced these NVIDIA packages: nvidia-580xx-dkms' "$d/log"
show_log_on_fail "$before" "$d"

# Explicitly installed user space needs nothing.
nv580_utils_explicit() {
    nv580_fstab
    printf '' | fx_cmd 0 pacman -Qqd
}
d="$tmp/rb-keep-explicit"
before=$fail
build "$d" nvidia-580xx nv580_utils_explicit
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "rollback keep explicit: setup rc" 0 "$rc"
check_true "rollback keep explicit: no install reason change" test -z "$(grep '^pacman -D' "$d/commands" || true)"
show_log_on_fail "$before" "$d"

# --- 32. [multilib] needed but not enabled ------------------------------------------
no_multilib_conf() {
    printf '[options]\nArchitecture = auto\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n' \
        | fx_file /etc/pacman.conf
}
# Turing + 580xx swap with lib32-nvidia-580xx-utils: refused before any change.
d="$tmp/ml-turing"
before=$fail
build "$d" turing-580xx-no-multilib r8125_fstab
snapshot "$d" > "$tmp/ml-turing.before"
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "multilib turing: rc" 20 "$rc"
unchanged "multilib turing" "$d" "$tmp/ml-turing.before"
check_true "multilib turing: says why" grep -q 'Replacing lib32-nvidia-580xx-utils needs \[multilib\], which is not enabled' "$d/log"
show_log_on_fail "$before" "$d"

# Maxwell to Volta pulling nvidia-580xx-utils from [cachyos]: check sees it
# (refused before any change) ...
d="$tmp/ml-pascal"
before=$fail
build "$d" nvidia-580xx-no-multilib nv580_fstab
snapshot "$d" > "$tmp/ml-pascal.before"
rc=$(run_setup "$d" setup)
check_eq "multilib pascal: rc" 20 "$rc"
unchanged "multilib pascal" "$d" "$tmp/ml-pascal.before"
show_log_on_fail "$before" "$d"
# ... and without a [cachyos] database for check (as setup runs offline
# before [cachyos] was ever synced), the pins step stops before installing.
ml_pascal_pins_only() {
    nv580_fstab
    printf 'Repository      : cachyos\nName            : nvidia-580xx-utils\nVersion         : 580.196.07-2\nDepends On      : libglvnd  opencl-nvidia-580xx=580.196.07  lib32-nvidia-580xx-utils=580.196.07\n' \
        | fx_cmd 0 pacman --config "$PCONF" --dbpath "$PDB" -Si cachyos/nvidia-580xx-utils
    rm -rf "$FX_CMD/syncdb/cachyos/nvidia-580xx-utils-"*
}
d="$tmp/ml-pascal-pins"
before=$fail
build "$d" nvidia-580xx-no-multilib ml_pascal_pins_only
rc=$(run_setup "$d" setup)
check_eq "multilib pascal pins: rc" 21 "$rc"
check_true "multilib pascal pins: no package transaction" test -z "$(grep -e '-Syu' "$d/commands" || true)"
check_true "multilib pascal pins: says why" grep -q 'Enable \[multilib\] in' "$d/log"
show_log_on_fail "$before" "$d"

# update: nvidia-580xx-dkms reinstalled on Turing with lib32 packages, no
# [multilib]: refused before any change.
tu_580xx_again_no_multilib() {
    tu_580xx_again
    printf 'lib32-nvidia-580xx-utils 580.196.07-1\n' >> "$FX_CMD/pacman_-Q.out"
    no_multilib_conf
}
d="$tmp/up-ml-turing"
before=$fail
build "$d" laptop-sdboot-hybrid tu_580xx_again_no_multilib
snapshot "$d" > "$tmp/up-ml-turing.before"
rc=$(run_cmd "$d" update "$ACCEPT")
check_eq "update multilib turing: rc" 20 "$rc"
unchanged "update multilib turing" "$d" "$tmp/up-ml-turing.before"
show_log_on_fail "$before" "$d"

# --- 33. [cachyos] record and rollback: edge cases ------------------------------------
# No record, nvidia-580xx-utils inferred (same version), but
# lib32-opencl-nvidia-580xx is a signed [cachyos] build of another version
# (unsure). The pins fit, so update runs, but it must not write a record:
# the next update would no longer infer and explain.
rec_legacy_unsure() {
    rec_legacy_same
    sed -i 's/^lib32-opencl-nvidia-580xx .*/lib32-opencl-nvidia-580xx 580.142-1/' "$FX_CMD/pacman_-Q.out"
}
d="$tmp/rec-legacy-unsure"
before=$fail
build "$d" laptop-sdboot-hybrid rec_legacy_unsure
rc=$(run_cmd "$d" update)
check_eq "record legacy unsure: rc" 0 "$rc"
check_true "record legacy unsure: no record written" test ! -e "$d/root$REC"
check_true "record legacy unsure: the command records the recognized ones too" \
    grep -qF "printf '%s\n' lib32-nvidia-580xx-utils nvidia-580xx-utils opencl-nvidia-580xx lib32-opencl-nvidia-580xx | sudo tee -a $REC" "$d/log"
rc=$(run_cmd "$d" update)
check_true "record legacy unsure: still explained on the next update" grep -q 'look like the \[cachyos\] builds' "$d/log"
show_log_on_fail "$before" "$d"

# An unsure nvidia-580xx-utils behind the pin is not called an AUR package.
d="$tmp/rec-legacy-moved-text"
before=$fail
build "$d" laptop-sdboot-hybrid rec_legacy_moved
rc=$(run_cmd "$d" update)
check_true "record legacy moved: not called an AUR build" test -z "$(grep 'nvidia-580xx-utils (AUR)' "$d/log" || true)"
check_true "record legacy moved: points at the explanation" grep -q 'it looks like the \[cachyos\] build' "$d/log"
show_log_on_fail "$before" "$d"

# A signed, same-version [cachyos] package that no EAC package depends on
# (installed by hand) is never adopted.
rec_legacy_unrelated() {
    rec_legacy_same
    printf 'yay 13.1.0-1\n' >> "$FX_CMD/pacman_-Q.out"
    printf 'yay\n' >> "$FX_CMD/pacman_-Qqm.out"
    fx_qi yay Signature "$FX_CACHYOS_PACKAGER"
    printf 'Repository      : cachyos\nName            : yay\nVersion         : 13.1.0-1\nPackager        : %s\n' "$FX_CACHYOS_PACKAGER" \
        | fx_cmd 0 pacman --config "$CONF" --dbpath "$CHECKDB" -Si cachyos/yay
}
d="$tmp/rec-legacy-unrelated"
before=$fail
build "$d" laptop-sdboot-hybrid rec_legacy_unrelated
rc=$(run_cmd "$d" update)
check_eq "record legacy unrelated: rc" 0 "$rc"
check_true "record legacy unrelated: not recorded" test -z "$(grep -x yay "$d/root$REC" || true)"
check_true "record legacy unrelated: still ignored like an AUR package" grep -q '^IgnorePkg = .*yay' "$d/root/etc/eac-arch/pacman.conf"
show_log_on_fail "$before" "$d"

# Recorded, but reinstalled from the AUR since: treated as an AUR package.
rec_now_aur() {
    rec_recorded
    fx_qi nvidia-580xx-utils None
}
d="$tmp/rec-now-aur"
before=$fail
build "$d" laptop-sdboot-hybrid rec_now_aur
rc=$(run_cmd "$d" update)
check_eq "record now aur: rc" 21 "$rc"
check_true "record now aur: says so" grep -q 'nvidia-580xx-utils is recorded as installed from \[cachyos\], but the installed build is a local (AUR) build' "$d/log"
check_true "record now aur: ignored again" grep -q '^IgnorePkg = .*nvidia-580xx-utils' "$d/root/etc/eac-arch/pacman.conf"
check_true "record now aur: no transaction" test ! -e "$d/commands"
show_log_on_fail "$before" "$d"

# Rollback: a recorded package that another installed package needs stays
# (pacman would refuse the whole removal); one that is gone is skipped; the
# install reason is restored only for kept packages still installed.
d="$tmp/rec-rb-edge"
before=$fail
build "$d" nvidia-580xx nv580_pull
rc=$(run_setup "$d" setup)
check_eq "record rollback edge: setup rc" 0 "$rc"
(
    FX_CMD=$d/cmd
    for p in nvidia-580xx-utils opencl-nvidia-580xx lib32-nvidia-580xx-utils; do
        printf '%s 580.196.07-2\n' "$p" >> "$FX_CMD/pacman_-Q.out"
    done
    printf 'Name            : lib32-nvidia-580xx-utils\nRequired By     : steam  nvidia-580xx-utils\nValidated By    : Signature\n' \
        | fx_cmd 0 pacman -Qi lib32-nvidia-580xx-utils
)
: > "$d/commands"
rc=$(run_rollback "$d" rollback)
check_eq "record rollback edge: rc" 0 "$rc"
check_eq "record rollback edge: needed and missing packages left out" \
    "pacman -Rns linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-signing-key sbctl sbsigntools tpm2-tools linux-cachyos-eac-nvidia-580xx nvidia-580xx-utils opencl-nvidia-580xx" \
    "$(grep '^pacman -Rns' "$d/commands")"
check_true "record rollback edge: says what stays" grep -q 'Left installed because other packages need them: lib32-nvidia-580xx-utils' "$d/log"
show_log_on_fail "$before" "$d"

d="$tmp/rb-keep-gone"
before=$fail
build "$d" nvidia-580xx nv580_utils_dep
rc=$(run_setup_args "$d" setup "$ACCEPT")
check_eq "rollback keep gone: setup rc" 0 "$rc"
sed -i '/^nvidia-580xx-utils /d' "$d/cmd/pacman_-Q.out"
: > "$d/commands"
rc=$(run_rollback "$d" rollback)
check_eq "rollback keep gone: rc" 0 "$rc"
check_true "rollback keep gone: no install reason change for a removed package" test -z "$(grep '^pacman -D' "$d/commands" || true)"
show_log_on_fail "$before" "$d"

# setup: the transaction is declined (pacman's "Remove ...? [y/N]" answered n):
# the install reasons are put back right away.
d="$tmp/keep-declined"
before=$fail
build "$d" nvidia-580xx nv580_utils_dep
rc=0
EAC_ARCH_CMD_FAIL='pacman --config*-Syu*' run_setup_args "$d" setup "$ACCEPT" > /dev/null || true
check_eq "keep declined: install reason marked, transaction, reason restored" "pacman -D --asexplicit nvidia-580xx-utils
$nv580_pkg_line
pacman -D --asdeps nvidia-580xx-utils" "$(grep -e '^pacman -D' -e '-Syu' "$d/commands")"
check_true "keep declined: no boot entry" test ! -e "$d/root/boot/loader/entries/cachyos-eac.conf"
show_log_on_fail "$before" "$d"

printf 'setup: %d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -ne 0 ]; then
    exit 1
fi
