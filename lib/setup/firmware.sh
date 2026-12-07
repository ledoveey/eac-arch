# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Setup step: instructions for the one visit to the firmware setup, between
# phase 1 and phase 2. Vendor steps come from share/quirks/*.conf
# (firmware=... lines); everything else is generic.
#
# Goal of the visit, in one go: clear the Secure Boot keys (Setup Mode) AND
# enable Secure Boot. Phase 2 then enrolls your keys + Microsoft + the
# CachyOS EAC CA from Linux; Secure Boot enforces as soon as a PK exists.

firmware_steps() {
    # Prints the numbered steps for this machine.
    local n=0 line name
    _step() {
        n=$((n + 1))
        printf '  %d. %s\n' "$n" "$*"
    }
    name=$(quirk_get name)
    if [ -n "$name" ]; then
        printf 'Firmware setup, %s:\n' "$name"
    else
        printf 'Firmware setup (generic; menu names differ between vendors):\n'
    fi
    _step "Enter the firmware setup (for example: systemctl reboot --firmware-setup)."
    if [ "${FW_SETUP_MODE:-}" = 1 ]; then
        _step "The Secure Boot keys are already cleared (Setup Mode): leave them cleared, do not restore factory keys."
    else
        while IFS= read -r line; do
            if [ -n "$line" ]; then
                _step "$line"
            fi
        done < <(quirk_get firmware)
        if [ -z "$(quirk_get firmware)" ]; then
            _step "Find the Secure Boot key management and clear all keys (\"Clear Secure Boot keys\", \"Delete all Secure Boot variables\" or \"Reset to Setup Mode\"). Do not restore the factory keys."
        fi
    fi
    _step "Set Secure Boot to Enabled in the same visit (it starts enforcing once phase 2 enrolls the keys)."
    if has_finding tpm.no-sha256; then
        _step "TPM settings: activate the SHA-256 PCR bank."
    fi
    if has_finding iommu.off; then
        _step "Enable the IOMMU (AMD: SVM and IOMMU / AMD-Vi)."
    fi
    if has_finding iommu.off-intel; then
        _step "Make sure Intel VT-d is enabled."
    fi
    _step "Make \"Linux Boot Manager\" the first boot option, if the firmware did not keep it first."
    _step "Save and exit. Boot Linux normally (not the EAC entry) and run: sudo eac-arch setup"
    printf '\nIf Linux no longer boots: turn Secure Boot off again in the firmware; nothing else changed.\n'
    printf 'Clearing the keys also clears dbx (revoked signatures); setup tells you how to restore it at the end.\n'
    if [ "$(quirk_get setupmode_after_reset)" = yes ]; then
        printf 'This firmware updates its Setup Mode state only after a reset; that is expected.\n'
    fi
}

setup_firmware_guide() {
    local f
    f="$EAC_ARCH_STATE_DIR/firmware-steps.txt"
    printf '\n'
    firmware_steps
    # Saved, so the steps can be read again from another device or after the
    # reboot. Contains no machine identifiers, only menu names.
    firmware_steps | act_write "$f" 644
    printf '\nThese steps are saved in %s.\n' "$f"
}
