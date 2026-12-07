# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Setup phase 2: Secure Boot keys, after the firmware visit.
#
# Follows eac-setup and the CachyOS wiki (Easy Anti-Cheat, systemd-boot):
#   - in Setup Mode: sbctl create-keys (if there are none yet), then
#     sbctl enroll-keys --microsoft --custom [--firmware-builtin]
#     --custom enrolls the CachyOS EAC CA, which cachyos-eac-signing-key
#     puts into sbctl's directory for custom certificates;
#     --firmware-builtin only when the firmware has default keys (dbDefault)
#     and the vendor quirks allow it (not on ASUS / Gigabyte);
#   - not in Setup Mode, with sbctl keys already present: append only the
#     custom db certificate (--append --partial db --custom --ignore-immutable).
# Then the normal kernels (or their unified kernel images) are signed with
# your own db key via `sbctl sign -s`, so sbctl's pacman hook re-signs them
# on every update. The EAC kernel and the CachyOS systemd-boot are never
# signed with your keys: they carry CachyOS's signature.

SBCTL_DIR=/var/lib/sbctl/keys
SBCTL_KEK_KEY=$SBCTL_DIR/KEK/KEK.key
SBCTL_DB_KEY=$SBCTL_DIR/db/db.key
SBCTL_DB_CERT=$SBCTL_DIR/db/db.pem
KEYS_MODE=""   # setup-mode | append

sbctl_keys_exist() {
    if [ ! -f "$(sysfile "$SBCTL_KEK_KEY")" ]; then
        return 1
    fi
    [ -f "$(sysfile "$SBCTL_DB_KEY")" ]
}

enroll_flags() {
    # Prints the sbctl enroll-keys arguments for this machine, one per line.
    if [ "$KEYS_MODE" = append ]; then
        printf '%s\n' --append --partial db --custom --ignore-immutable
        return 0
    fi
    printf '%s\n' --microsoft --custom
    if efivar_exists dbDefault "$EFI_GLOBAL_GUID"; then
        if [ "$(quirk_get enroll_firmware_builtin)" != no ]; then
            printf '%s\n' --firmware-builtin
        fi
    fi
}

normal_boot_files() {
    # Files the firmware verifies when a normal kernel boots: each installed
    # Arch kernel's unified kernel image, or its vmlinuz. Existing files only.
    local k preset uki f
    for k in $(pkg_kernels); do
        preset=$(sysfile "/etc/mkinitcpio.d/$k.preset")
        uki=""
        if [ -f "$preset" ]; then
            uki=$(conf_scalar "$preset" default_uki || true)
        fi
        if [ -n "$uki" ]; then
            f=$uki
        else
            f="/boot/vmlinuz-$k"
        fi
        if [ -f "$(sysfile "$f")" ]; then
            printf '%s\n' "$f"
        fi
    done
}

setup_keys_preflight() {
    # Decides KEYS_MODE; refuses (rc 6) when the firmware visit is not done.
    local esp_sd
    if [ "$BOOT_LOADER" != systemd-boot ]; then
        die "This boot did not use systemd-boot. Make \"Linux Boot Manager\" the first boot option in the firmware, boot it, and run setup again." 6
    fi
    esp_sd="$BOOT_ESP/EFI/systemd/systemd-bootx64.efi"
    if ! cmp -s -- "$(sysfile "$SD_SIGNED")" "$(sysfile "$esp_sd")"; then
        die "$esp_sd is not the CachyOS-signed build; run phase 1 again (remove $EAC_ARCH_STATE_DIR/state first)" 6
    fi
    if [ "$FW_SETUP_MODE" = 1 ]; then
        KEYS_MODE=setup-mode
    elif sbctl_keys_exist; then
        KEYS_MODE=append
    else
        firmware_steps
        die "The firmware is not in Setup Mode: clear the Secure Boot keys in the firmware (steps above), then run setup again." 6
    fi
    if [ -z "$(normal_boot_files)" ]; then
        die "No normal kernel found to sign; refusing to enroll keys that would leave nothing bootable with Secure Boot on" 20
    fi
}

setup_keys_plan() {
    local f
    cat <<EOF

Steps:
EOF
    if [ "$KEYS_MODE" = setup-mode ]; then
        if sbctl_keys_exist; then
            printf '  1. Reuse your existing sbctl keys in %s.\n' "$SBCTL_DIR"
        else
            printf '  1. Create your own Secure Boot keys (sbctl create-keys, %s).\n' "$SBCTL_DIR"
        fi
        printf '  2. Enroll them with Microsoft'"'"'s keys and the CachyOS EAC CA: sbctl enroll-keys %s\n' "$(enroll_flags | tr '\n' ' ')"
    else
        printf '  1. Not in Setup Mode, sbctl keys present: append the CachyOS EAC CA to db only.\n'
        printf '  2. sbctl enroll-keys %s\n' "$(enroll_flags | tr '\n' ' ')"
    fi
    printf '  3. Sign your normal kernel(s) with your own key (sbctl sign -s):\n'
    while IFS= read -r f; do
        printf '       %s\n' "$f"
    done < <(normal_boot_files)
    printf '  4. Verify db and the signatures.\n'
    if has_finding luks.tpm; then
        printf '\n%s\n' "$(_c '1;33' 'A LUKS volume is unlocked by the TPM: new keys change PCR 7, so have the passphrase or recovery key ready.')"
    fi
}

setup_keys() {
    local flags=() f
    # The Secure Boot variables are saved; the sbctl keys are not copied
    # (private keys stay in one place).
    for f in PK KEK db dbx; do
        act_backup "$(efivar_path "$f" "$(_efi_guid_for "$f")")"
    done
    if ! sbctl_keys_exist; then
        info "Creating your Secure Boot keys"
        act_run - sbctl create-keys
    fi
    mapfile -t flags < <(enroll_flags)
    info "Enrolling keys: sbctl enroll-keys ${flags[*]}"
    act_run - sbctl enroll-keys "${flags[@]}"
    while IFS= read -r f; do
        info "Signing $f with your db key"
        act_run "sbctl remove-file $f" sbctl sign -s "$f"
    done < <(normal_boot_files)
}

setup_keys_verify() {
    # Read-only. Prints every problem; rc 1 if any.
    local bad=0 f out
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Verification runs after the real changes (skipped in dry-run)"
        return 0
    fi
    info "Verifying the enrolled keys and signatures"
    if efivar_contains db "$EFI_IMAGE_SECURITY_GUID" "CachyOS EAC CA"; then
        ok "CachyOS EAC CA is in db"
    else
        err "CachyOS EAC CA is not in db"
        bad=1
    fi
    if [ "$KEYS_MODE" = setup-mode ]; then
        if efivar_contains db "$EFI_IMAGE_SECURITY_GUID" "Microsoft"; then
            ok "Microsoft certificates are in db"
        else
            err "No Microsoft certificate in db (GPU option ROMs may not run)"
            bad=1
        fi
        if [ "$(efivar_size PK "$EFI_GLOBAL_GUID")" -gt 0 ]; then
            ok "A platform key (PK) is enrolled"
        else
            if [ "$(quirk_get setupmode_after_reset)" = yes ]; then
                warn "PK not visible yet; this firmware shows it only after a reset (checked after the reboot)"
            else
                err "No platform key (PK) enrolled"
                bad=1
            fi
        fi
    fi
    while IFS= read -r f; do
        if out=$(cmd_output sbverify --cert "$SBCTL_DB_CERT" "$f" 2>&1); then
            ok "$f is signed with your db key"
        else
            err "$f is not signed with your db key (${out##*$'\n'})"
            bad=1
        fi
    done < <(normal_boot_files)
    return "$bad"
}

setup_finish_check() {
    # After the reboot that follows phase 2: Secure Boot enforced, normal
    # kernel running. Read-only; prints problems, rc 1 if any.
    local bad=0 kernel
    if [ "$FW_SECURE_BOOT" = 1 ]; then
        if [ "$FW_SETUP_MODE" = 0 ]; then
            ok "Secure Boot is enforced"
        else
            err "Secure Boot reports enabled, but the firmware is still in Setup Mode"
            bad=1
        fi
    else
        err "Secure Boot is not enabled: enable it in the firmware (the keys stay enrolled)"
        bad=1
    fi
    if [ "$FW_EAC_CA_IN_DB" -eq 1 ]; then
        ok "CachyOS EAC CA is in db"
    else
        err "CachyOS EAC CA is not in db"
        bad=1
    fi
    kernel=$(cmd_output uname -r)
    case "$kernel" in
        *cachyos-eac*)
            err "Running the EAC kernel; boot your normal kernel for this check"
            bad=1 ;;
        *)
            if [ "$bad" -eq 0 ]; then
                ok "Your normal kernel boots with Secure Boot enforced ($kernel)"
            else
                info "Running your normal kernel ($kernel)"
            fi ;;
    esac
    return "$bad"
}
