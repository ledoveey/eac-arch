# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: disk encryption. After setup the initramfs lives on the
# unencrypted ESP, so a LUKS keyfile must never be packed into it. A LUKS
# slot sealed to the TPM against PCR 7 stops unlocking when the Secure Boot
# keys change.

_lsblk_field() {
    # _lsblk_field <line> <FIELD>: value of FIELD="..." in an lsblk -P line.
    sed -n "s/.*\\b$2=\"\\([^\"]*\\)\".*/\\1/p" <<< "$1"
}

_keyfile_in_initramfs() {
    # _keyfile_in_initramfs <path>: a key-looking file packed into the image.
    case "${1,,}" in
        *keyfile*|*.key|*.bin|*crypto_key*|/etc/cryptsetup-keys.d/*|*luks*key*) return 0 ;;
    esac
    return 1
}

detect_crypto() {
    local area=crypto out line name type fstype mounts luks=() rootsrc vars files f cmdline arg val
    local tab="" tpm=0 dev enrolled

    mount_load
    rootsrc=$(mount_field / 3)
    if out=$(cmd_output lsblk -P -p -o NAME,TYPE,FSTYPE,MOUNTPOINTS 2>/dev/null); then
        while IFS= read -r line; do
            name=$(_lsblk_field "$line" NAME)
            type=$(_lsblk_field "$line" TYPE)
            fstype=$(_lsblk_field "$line" FSTYPE)
            mounts=$(_lsblk_field "$line" MOUNTPOINTS)
            if [ "$fstype" = crypto_LUKS ]; then
                luks+=("$name")
            fi
            if [ "$type" = crypt ]; then
                case "\\x0a$mounts\\x0a" in
                    *'\x0a/\x0a'*) ROOT_ENCRYPTED=1 ;;
                esac
                if [ "$name" = "$rootsrc" ]; then
                    ROOT_ENCRYPTED=1
                fi
            fi
        done <<< "$out"
    fi
    if [ "$ROOT_ENCRYPTED" -eq 0 ]; then
        if [ "${#luks[@]}" -gt 0 ]; then
            case "$rootsrc" in
                /dev/mapper/*) ROOT_ENCRYPTED=1 ;;
            esac
        fi
    fi

    if [ "${#luks[@]}" -eq 0 ]; then
        add_finding info "$area" luks.none "No LUKS encryption found"
        return 0
    fi
    if [ "$ROOT_ENCRYPTED" -eq 1 ]; then
        add_finding info "$area" luks.root "Root file system is on LUKS"
    else
        add_finding info "$area" luks.other "LUKS volumes present (${#luks[@]})"
    fi

    # Keyfiles that would end up in the initramfs on the ESP.
    if vars=$(mkinitcpio_vars); then
        files=$(sed -n 's/^FILES //p' <<< "$vars")
        for f in $files; do
            if _keyfile_in_initramfs "$f"; then
                add_finding blocker "$area" luks.keyfile-files "mkinitcpio FILES contains $f" \
                    "After setup the initramfs sits on the unencrypted ESP: remove the keyfile from FILES and unlock with a passphrase or the TPM."
            fi
        done
    fi
    cmdline=$(sys_cat /proc/cmdline || true)
    for arg in $cmdline; do
        case "$arg" in
            cryptkey=*|rd.luks.key=*)
                val=${arg#*=}
                case "$val" in
                    rootfs:*|/*)
                        add_finding blocker "$area" luks.keyfile-cmdline "Kernel command line reads a keyfile from the initramfs ($arg)" \
                            "After setup the initramfs sits on the unencrypted ESP: remove the embedded keyfile." ;;
                esac ;;
            rd.luks.options=*tpm2*)
                tpm=1 ;;
        esac
    done
    if tab=$(sys_cat /etc/crypttab.initramfs 2>/dev/null); then
        while read -r name dev f val; do
            case "$name" in
                ''|'#'*) continue ;;
            esac
            case "$f" in
                ''|-|none) ;;
                /dev/*|UUID=*|LABEL=*|PARTUUID=*) ;;
                *)
                    add_finding blocker "$area" luks.keyfile-crypttab "/etc/crypttab.initramfs uses keyfile $f for $name" \
                        "It is copied into the initramfs on the unencrypted ESP: remove it." ;;
            esac
            case "$val" in
                *tpm2-device*) tpm=1 ;;
            esac
        done <<< "$tab"
    fi
    if tab=$(sys_cat /etc/crypttab 2>/dev/null); then
        if grep -q 'tpm2-device' <<< "$tab"; then
            tpm=1
        fi
    fi

    # cryptsetup luksDump only reads the header; systemd-cryptenroll stores
    # TPM2 enrollments as "systemd-tpm2" tokens. Only matched, never printed.
    if is_root; then
        if have_cmd cryptsetup; then
            for dev in "${luks[@]}"; do
                enrolled=$(cmd_output cryptsetup luksDump "$dev" 2>/dev/null || true)
                if grep -q 'systemd-tpm2' <<< "$enrolled"; then
                    tpm=1
                fi
            done
        fi
    fi
    if [ "$tpm" -eq 1 ]; then
        add_finding warn "$area" luks.tpm "A LUKS volume is unlocked by the TPM" \
            "Changing the Secure Boot keys changes PCR 7: have the passphrase or recovery key ready, re-enroll the TPM slot after setup."
    elif is_root; then
        add_finding ok "$area" luks.no-tpm "No TPM-bound LUKS slots"
    else
        add_finding root "$area" luks.tpm-unknown "TPM-bound LUKS slots not checked (reading LUKS headers needs root)"
    fi
}
