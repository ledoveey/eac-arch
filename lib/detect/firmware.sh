# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: UEFI, Secure Boot state, enrolled keys, vendor quirks.

FW_UEFI=0
FW_SECURE_BOOT=""   # 1 / 0 / "" (unknown)
FW_SETUP_MODE=""
FW_EAC_CA_IN_DB=0
FW_BOARD_VENDOR=""

detect_firmware() {
    local area=firmware size sys_vendor bios_vendor board_name name note

    if [ ! -d "$(sysfile /sys/firmware/efi)" ]; then
        add_finding blocker "$area" uefi.missing "Booted in legacy BIOS (CSM) mode, not UEFI" \
            "EAC needs UEFI Secure Boot. Converting a BIOS install is out of scope."
        return 0
    fi
    FW_UEFI=1
    size=$(sys_first_line /sys/firmware/efi/fw_platform_size || true)
    if [ "$size" = 32 ]; then
        add_finding blocker "$area" uefi.32bit "32-bit UEFI firmware"
        return 0
    fi
    add_finding ok "$area" uefi.ok "UEFI boot"

    FW_BOARD_VENDOR=$(sys_first_line /sys/class/dmi/id/board_vendor || true)
    sys_vendor=$(sys_first_line /sys/class/dmi/id/sys_vendor || true)
    bios_vendor=$(sys_first_line /sys/class/dmi/id/bios_vendor || true)
    board_name=$(sys_first_line /sys/class/dmi/id/board_name || true)
    add_finding info "$area" vendor "Board: ${FW_BOARD_VENDOR:-unknown} ${board_name}; firmware: ${bios_vendor:-unknown}"
    if quirks_find "$FW_BOARD_VENDOR" "$sys_vendor"; then
        name=$(quirk_get name)
        while IFS= read -r note; do
            if [ -n "$note" ]; then
                add_finding info "$area" "quirk.$(basename "$QUIRK_FILE" .conf)" "$name: $note"
            fi
        done < <(quirk_get note)
    else
        add_finding info "$area" quirk.none "No known quirks for this vendor; generic firmware instructions will be used"
    fi

    FW_SECURE_BOOT=$(efivar_u8 SecureBoot "$EFI_GLOBAL_GUID" || true)
    FW_SETUP_MODE=$(efivar_u8 SetupMode "$EFI_GLOBAL_GUID" || true)
    if [ -z "$FW_SECURE_BOOT" ]; then
        add_finding blocker "$area" sb.unsupported "Firmware does not report Secure Boot support"
        return 0
    fi

    if [ "$FW_SECURE_BOOT" = 1 ]; then
        if [ "$FW_SETUP_MODE" = 0 ]; then
            add_finding ok "$area" sb.enforced "Secure Boot enabled, not in Setup Mode"
        else
            add_finding warn "$area" sb.enabled-setup "Secure Boot reported enabled while in Setup Mode (not enforced)"
        fi
    elif [ "$FW_SETUP_MODE" = 1 ]; then
        add_finding change "$area" sb.setup-mode "Setup Mode: keys are cleared, Secure Boot not enforced" \
            "setup enrolls your keys + Microsoft + CachyOS EAC CA, then you enable Secure Boot in the firmware."
    else
        add_finding change "$area" sb.disabled "Secure Boot is off; existing (factory) keys are enrolled" \
            "In one firmware visit: clear the Secure Boot keys (Setup Mode) and enable Secure Boot."
    fi

    if efivar_contains db "$EFI_IMAGE_SECURITY_GUID" "CachyOS EAC CA"; then
        FW_EAC_CA_IN_DB=1
        add_finding ok "$area" db.eac-ca "CachyOS EAC CA is enrolled in db"
    fi
    if [ "$FW_SETUP_MODE" != 1 ]; then
        if efivar_contains db "$EFI_IMAGE_SECURITY_GUID" "Microsoft"; then
            :
        else
            add_finding warn "$area" db.no-microsoft "No Microsoft certificate in db" \
                "Without Microsoft keys, GPU option ROMs may not run with Secure Boot on; setup always enrolls them."
        fi
    fi
    if [ "$FW_SECURE_BOOT" = 1 ]; then
        if [ "$(efivar_size dbx "$EFI_IMAGE_SECURITY_GUID")" -eq 0 ]; then
            add_finding warn "$area" dbx.empty "dbx (revoked signatures) is empty" \
                "Clearing keys also removes dbx. Restore it: fwupdmgr refresh && fwupdmgr update (UEFI dbx)."
        fi
    fi
}
