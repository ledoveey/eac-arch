# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Read-only access to UEFI variables (efivarfs) and boot entries.
# efivarfs files start with 4 bytes of attributes, followed by the data.

EFI_GLOBAL_GUID=8be4df61-93ca-11d2-aa0d-00e098032b8c
EFI_IMAGE_SECURITY_GUID=d719b2cb-3d3a-4596-a3bc-dad00e67656f   # db, dbx
EFI_LOADER_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f           # systemd-boot / stub
EFIVARS=/sys/firmware/efi/efivars

efivar_path() {
    # efivar_path <name> <guid>: absolute path (without sysroot).
    printf '%s/%s-%s' "$EFIVARS" "$1" "$2"
}

efivar_exists() {
    [ -e "$(sysfile "$(efivar_path "$1" "$2")")" ]
}

efivar_u8() {
    # efivar_u8 <name> <guid>: first data byte as a decimal number.
    local p v
    p=$(efivar_path "$1" "$2")
    if ! sys_readable "$p"; then
        return 1
    fi
    v=$(od -An -tu1 -j4 -N1 -- "$(sysfile "$p")")
    v=${v//[[:space:]]/}
    if [ -z "$v" ]; then
        return 1
    fi
    printf '%s' "$v"
}

efivar_size() {
    # efivar_size <name> <guid>: data size in bytes (0 if missing).
    local p n
    p=$(sysfile "$(efivar_path "$1" "$2")")
    if [ ! -e "$p" ]; then
        printf '0'
        return 0
    fi
    n=$(wc -c < "$p")
    n=$((n - 4))
    if [ "$n" -lt 0 ]; then
        n=0
    fi
    printf '%s' "$n"
}

efivar_string() {
    # efivar_string <name> <guid>: UTF-16LE string variable as ASCII.
    local p
    p=$(efivar_path "$1" "$2")
    if ! sys_readable "$p"; then
        return 1
    fi
    tail -c +5 -- "$(sysfile "$p")" | tr -d '\000'
}

efivar_contains() {
    # efivar_contains <name> <guid> <text>: the variable data contains <text>.
    # Good enough to find a certificate by its subject name in db/KEK, since
    # X.509 names are stored as plain ASCII.
    local p
    p=$(efivar_path "$1" "$2")
    if ! sys_readable "$p"; then
        return 1
    fi
    LC_ALL=C grep -aqF -- "$3" "$(sysfile "$p")"
}

# --- efibootmgr ------------------------------------------------------------

EFIBOOTMGR_OUT=""

efi_load_bootmgr() {
    # Captures efibootmgr output once (never grep a live pipe under pipefail).
    if [ -n "$EFIBOOTMGR_OUT" ]; then
        return 0
    fi
    if ! have_cmd efibootmgr; then
        return 1
    fi
    if ! EFIBOOTMGR_OUT=$(cmd_output efibootmgr 2>/dev/null); then
        EFIBOOTMGR_OUT=""
        return 1
    fi
}

efi_boot_current() {
    sed -n 's/^BootCurrent: *\([0-9A-Fa-f]\{4\}\).*/\1/p' <<< "$EFIBOOTMGR_OUT"
}

efi_boot_entry() {
    # efi_boot_entry <XXXX>: the full line of Boot<XXXX>.
    sed -n "/^Boot$1[* ] /p" <<< "$EFIBOOTMGR_OUT"
}

efi_entry_label() {
    # efi_entry_label <line>: label between "BootXXXX* " and the tab.
    local line=$1
    line=${line#Boot????? }
    printf '%s' "${line%%$'\t'*}"
}

efi_entry_ids_by_label() {
    # efi_entry_ids_by_label <label>: Boot numbers whose label matches exactly.
    local line label
    while IFS= read -r line; do
        case "$line" in
            Boot[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]*) ;;
            *) continue ;;
        esac
        label=$(efi_entry_label "$line")
        if [ "$label" = "$1" ]; then
            printf '%s\n' "${line:4:4}"
        fi
    done <<< "$EFIBOOTMGR_OUT"
}
