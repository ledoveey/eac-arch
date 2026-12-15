# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# `eac-arch rollback`: undoes setup, newest phase first, one phase per run,
# from the journal that lib/actions.sh writes ($EAC_ARCH_STATE_DIR/journal).
#
# Records of the phase are undone in reverse order:
#   write / copy   the saved copy is put back, or a new file is removed
#                  (removed files are saved in the rollback backup first)
#   mkdir          removed when empty
#   run            its recorded undo command runs; "-" means nothing to undo
#   backup, note   nothing (but see "missing files" below)
# Each undone record gets an "undone <phase> <line>" note, so a rollback
# that stopped half way continues where it stopped.
# Afterwards, files that the phase backed up and that are missing now (for
# example the firmware fallback loader that `bootctl remove` deleted) are
# restored from the backup, never overwriting anything.
#
# What cannot be undone from Linux is said so, not hidden:
#   - enrolled Secure Boot keys: restore the factory keys in the firmware;
#   - the system upgrade done with the EAC packages stays.
#
# Rollback of phase 1 refuses while Secure Boot is enforced (the old boot
# loader is not signed) or while the EAC kernel is running.
#
# Exit codes: 0 done (or nothing to undo), 1 error, 2 usage, 4 declined,
# 6 refused for now (see message).

# shellcheck source=check.sh
. "$EAC_ARCH_LIB/check.sh"
# shellcheck source=actions.sh
. "$EAC_ARCH_LIB/actions.sh"

RB_RECORDS=()      # "<line>\t<record>" of the phase, newest first
declare -A RB_UNDONE=()
RB_ESP_OLD=""      # old ESP mount point, if phase 1 moved the ESP
RB_PHASE=""        # phase being undone
RB_UNDO_LINE=""    # rb_undo_resolve
RB_CACHYOS_KEPT="" # recorded [cachyos] packages other packages still need
RB_REPLACED=""     # packages the phase replaced (journal note "replaced: ...")

rollback_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] rollback

Undoes the newest setup phase from the journal in /var/lib/eac-arch; run it
again for the phase before. Asks once per run. Needs root, except with
--dry-run.

  after phase 2   your normal kernels are removed from sbctl's signing list and
                  game fixes are removed; the enrolled keys stay (restore factory
                  keys in the firmware)
  after phase 1   boot entries, systemd-boot, the EAC packages, the pacman
                  changes and the ESP move are undone; needs Secure Boot off

Exit codes: 0 done, 4 declined, 6 refused for now (see the message).
EOF
}

rb_unquote() {
    # rb_unquote <%q-quoted word>: the original string. Only the plain
    # backslash form is accepted; nothing is evaluated.
    local w=$1 out="" c i
    case "$w" in
        "''") printf '\n'; return 0 ;;
        "\$'"*) return 1 ;;
    esac
    for ((i = 0; i < ${#w}; i++)); do
        c=${w:i:1}
        if [ "$c" = "\\" ]; then
            i=$((i + 1))
            c=${w:i:1}
        fi
        out+=$c
    done
    printf '%s\n' "$out"
}

rb_phase() {
    # The phase to undo, from the setup state.
    case "$(state_get phase)" in
        complete|2-done|2-running) printf 'phase2' ;;
        1-done|1-running) printf 'phase1' ;;
        *) return 1 ;;
    esac
}

rb_load() {
    # rb_load <phase>: fills RB_RECORDS (newest first) and RB_UNDONE.
    local phase=$1 j n=0 line f
    local -a recs=()
    RB_RECORDS=()
    RB_UNDONE=()
    RB_ESP_OLD=""
    RB_REPLACED=""
    j=$(sysfile "$EAC_ARCH_STATE_DIR/journal")
    if [ ! -f "$j" ]; then
        return 1
    fi
    while IFS= read -r line; do
        n=$((n + 1))
        IFS=$'\t' read -r -a f <<< "$line"
        if [ "${f[2]:-}" = note ]; then
            case "$(rb_unquote "${f[3]:-}")" in
                "undone $phase "*)
                    RB_UNDONE[$(rb_unquote "${f[3]}" | awk '{ print $3 }')]=1 ;;
                "replaced: "*)
                    if [ "${f[1]:-}" = "$phase" ]; then
                        RB_REPLACED=$(rb_unquote "${f[3]}")
                        RB_REPLACED=${RB_REPLACED#replaced: }
                    fi ;;
            esac
            continue
        fi
        # Undoing phase 2 also undoes what the final run and `eac-arch fix`
        # added after it (game fixes).
        case "$phase:${f[1]:-}" in
            "$phase:$phase"|phase2:finish|phase2:fix) ;;
            *) continue ;;
        esac
        recs+=("$n"$'\t'"$line")
        if [ "${f[2]}" = run ]; then
            if [ "$(rb_unquote "${f[4]:-}")" = umount ]; then
                RB_ESP_OLD=$(rb_unquote "${f[5]:-}")
            fi
        fi
    done < "$j"
    for ((n = ${#recs[@]} - 1; n >= 0; n--)); do
        RB_RECORDS+=("${recs[$n]}")
    done
}

rb_own_file() {
    # rb_own_file </path>: eac-arch's own state, journal and backups; never
    # undone record by record (the state is reset at the end).
    case "$1" in
        "$EAC_ARCH_STATE_DIR"/*) return 0 ;;
    esac
    return 1
}

rb_describe() {
    # rb_describe <action> <args...>: one line for the plan, or nothing.
    local action=$1
    shift
    case "$action" in
        write|copy)
            local path copy
            if [ "$action" = write ]; then path=$1; copy=$2; else path=$2; copy=$3; fi
            if rb_own_file "$path"; then
                return 0
            fi
            if [ "$copy" = - ]; then
                printf 'remove %s\n' "$path"
            else
                printf 'restore %s\n' "$path"
            fi ;;
        mkdir)
            if ! rb_own_file "$1"; then
                printf 'remove directory %s (if empty)\n' "$1"
            fi ;;
        run)
            if [ "$1" != - ]; then
                rb_undo_resolve "$1"
                if [ "$RB_UNDO_LINE" != - ]; then
                    printf 'run: %s   (undoes: %s)\n' "$RB_UNDO_LINE" "${*:2}"
                fi
            fi ;;
    esac
}

rb_undo_resolve() {
    # rb_undo_resolve <recorded undo>: sets RB_UNDO_LINE to the command line
    # rollback runs for it, or "-" when nothing is left to do.
    #   pacman -Rns (phase 1's transaction): also removes the packages
    #     recorded as installed from [cachyos] with the EAC packages, in the
    #     same transaction, so none is left behind without updates. Only
    #     those still installed, not local (AUR) builds now, and not needed
    #     by other installed packages: pacman would refuse the whole
    #     transaction (RB_CACHYOS_KEPT lists the ones left in place).
    #   pacman -D --asdeps (setup's kept user space): only the packages
    #     still installed; pacman refuses missing targets.
    local line=$1 p r req ok args=""
    case "$RB_PHASE:$line" in
        "phase1:pacman -Rns "*) ;;
        "phase1:pacman -D --asdeps "*)
            for p in ${line#pacman -D --asdeps }; do
                if pkg_installed "$p"; then
                    args="$args $p"
                fi
            done
            if [ -z "$args" ]; then
                RB_UNDO_LINE=-
            else
                RB_UNDO_LINE="pacman -D --asdeps$args"
            fi
            return 0 ;;
        *) RB_UNDO_LINE=$line; return 0 ;;
    esac
    RB_CACHYOS_KEPT=""
    for p in $CACHYOS_RECORDED; do
        case " $line " in
            *" $p "*) continue ;;
        esac
        if ! pkg_installed "$p"; then
            continue
        fi
        if pkg_local_build "$p"; then
            continue
        fi
        ok=1
        req=$(pkg_qi_field "$p" "Required By" || true)
        for r in $req; do
            case "$r" in
                None) continue ;;
            esac
            case " ${line#pacman -Rns } $CACHYOS_RECORDED " in
                *" $r "*) ;;
                *) ok=0 ;;
            esac
        done
        if [ "$ok" -eq 1 ]; then
            line="$line $p"
        else
            RB_CACHYOS_KEPT="$RB_CACHYOS_KEPT $p"
        fi
    done
    RB_CACHYOS_KEPT=${RB_CACHYOS_KEPT# }
    RB_UNDO_LINE=$line
}

rb_fields() {
    # rb_fields <record>: prints the unquoted action and arguments, one per
    # line (time and phase dropped).
    local -a f
    local i
    IFS=$'\t' read -r -a f <<< "$1"
    for ((i = 2; i < ${#f[@]}; i++)); do
        if ! rb_unquote "${f[$i]}"; then
            return 1
        fi
    done
}

act_restore() {
    # act_restore </path> <copy>: put a saved copy back.
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "restore $1 from $2"
        return 0
    fi
    if [ ! -e "$(sysfile "$2")" ]; then
        err "backup copy $2 is missing; $1 left as it is"
        return 1
    fi
    if [ -e "$(sysfile "$1")" ]; then
        _act_save_or_die "$1" >/dev/null || exit 1
    fi
    mkdir -p -- "$(dirname -- "$(sysfile "$1")")"
    rm -rf -- "$(sysfile "$1")"
    cp -a -- "$(sysfile "$2")" "$(sysfile "$1")"
    act_journal restore "$1" "$2"
}

act_rmdir() {
    local d
    d=$(sysfile "$1")
    if [ ! -d "$d" ]; then
        return 0
    fi
    if [ -n "$(ls -A -- "$d")" ]; then
        warn "$1 is not empty; left in place"
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "rmdir $1"
        return 0
    fi
    rmdir -- "$d"
    act_journal rmdir "$1"
}

act_restore_missing() {
    # act_restore_missing </path> <copy>: restore files of a backup that are
    # missing now, never overwriting anything.
    local src dst missing
    src=$(sysfile "$2")
    dst=$(sysfile "$1")
    if [ ! -e "$src" ]; then
        return 0
    fi
    if [ -d "$src" ]; then
        missing=$(cd "$src" && find . -type f | while IFS= read -r f; do
            if [ ! -e "$dst/$f" ]; then printf '%s\n' "${f#./}"; fi
        done)
    elif [ ! -e "$dst" ]; then
        missing=.
    else
        missing=""
    fi
    if [ -z "$missing" ]; then
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "restore missing files of $1 from $2"
        return 0
    fi
    if [ -d "$src" ]; then
        mkdir -p -- "$dst"
        cp -a -n -- "$src/." "$dst/"
    else
        mkdir -p -- "$(dirname -- "$dst")"
        cp -a -n -- "$src" "$dst"
    fi
    act_journal restore-missing "$1" "$2"
}

rb_undo() {
    # rb_undo <action> <args...>: undo one record.
    local action=$1 path copy
    local -a undo
    shift
    case "$action" in
        write|copy)
            if [ "$action" = write ]; then path=$1; copy=$2; else path=$2; copy=$3; fi
            if rb_own_file "$path"; then
                return 0
            fi
            if [ "$copy" = - ]; then
                act_remove "$path"
            else
                act_restore "$path" "$copy" || return 1
            fi
            if [ "$path" = /etc/fstab ]; then
                act_run - systemctl daemon-reload
            fi ;;
        mkdir)
            if ! rb_own_file "$1"; then
                act_rmdir "$1"
            fi ;;
        run)
            if [ "$1" = - ]; then
                return 0
            fi
            rb_undo_resolve "$1"
            if [ "$RB_UNDO_LINE" = - ]; then
                return 0
            fi
            read -r -a undo <<< "$RB_UNDO_LINE"
            act_run - "${undo[@]}" ;;
    esac
}

rb_kernels_back() {
    # After moving the ESP back, /boot is the old directory again, which may
    # hold older kernels than the installed modules (the upgrade in phase 1
    # wrote the new ones to the ESP). Copy each installed kernel back, as the
    # mkinitcpio pacman hook does, and rebuild the initramfs images.
    local d base
    for d in "$(sysfile /usr/lib/modules)"/*; do
        if [ ! -f "$d/pkgbase" ]; then
            continue
        fi
        if [ ! -f "$d/vmlinuz" ]; then
            continue
        fi
        base=$(cat -- "$d/pkgbase")
        case "$base" in
            linux-cachyos-eac*) continue ;;
        esac
        act_copy "/usr/lib/modules/$(basename -- "$d")/vmlinuz" "/boot/vmlinuz-$base" 644
    done
    act_run - mkinitcpio -P
}

rb_cachyos_kept() {
    # Recorded [cachyos] packages that the package removal left installed
    # because other packages need them: they get no updates without
    # [cachyos] any more.
    if [ -z "$RB_CACHYOS_KEPT" ]; then
        return 0
    fi
    warn "Left installed because other packages need them: $RB_CACHYOS_KEPT (installed from [cachyos] by setup)."
    msg "They get no more updates without [cachyos]: replace them (for example with AUR builds) or"
    msg "remove them together with the packages that need them."
}

rb_replaced_note() {
    # The NVIDIA packages setup replaced are not reinstalled (they may come
    # from the AUR). The user space setup kept stays installed (it was
    # marked explicitly installed before the transaction, see
    # setup_keep_userspace).
    if [ -z "$RB_REPLACED" ]; then
        return 0
    fi
    printf '%s\n' "setup replaced these NVIDIA packages: $RB_REPLACED."
    printf '%s\n' "Rollback does not reinstall them (they may come from the AUR). Reinstall them to get"
    printf '%s\n' "your previous NVIDIA driver back on your normal kernels."
}

rb_preflight() {
    # rb_preflight <phase>: refuses (rc 6) when undoing now is unsafe.
    local kernel
    detect_firmware
    if [ "$1" != phase1 ]; then
        return 0
    fi
    if [ "${FW_SECURE_BOOT:-0}" = 1 ]; then
        if [ "${FW_SETUP_MODE:-}" != 1 ]; then
            err "Secure Boot is enforced: the boot loader from before setup is not signed and would not start."
            msg "Turn Secure Boot off in the firmware, boot, and run rollback again."
            return 6
        fi
    fi
    kernel=$(cmd_output uname -r)
    case "$kernel" in
        *cachyos-eac*)
            err "The EAC kernel is running; boot your normal kernel and run rollback again."
            return 6 ;;
    esac
}

cmd_rollback() {
    local phase rec line action
    local -a fields
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            -h|--help) rollback_usage; return 0 ;;
            *) err "rollback: unknown argument: $1"; rollback_usage >&2; return 2 ;;
        esac
        shift
    done
    if ! is_root; then
        if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
            err "rollback changes the boot chain and needs root: sudo eac-arch rollback"
            return 1
        fi
    fi
    if ! phase=$(rb_phase); then
        ok "Nothing to roll back: setup has not changed this system (no state in $EAC_ARCH_STATE_DIR)."
        return 0
    fi
    if ! rb_load "$phase"; then
        die "no journal in $EAC_ARCH_STATE_DIR; cannot roll back $phase automatically" 1
    fi
    rb_preflight "$phase" || return
    RB_PHASE=$phase
    pkgs_load || true
    cachyos_record_load
    cachyos_record_drop_local

    info "eac-arch rollback of $phase"
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        info "Dry run: shows every change, changes nothing"
    fi
    printf '\nUndo, newest first:\n'
    for rec in "${RB_RECORDS[@]}"; do
        line=${rec%%$'\t'*}
        if [ -n "${RB_UNDONE[$line]:-}" ]; then
            continue
        fi
        if ! mapfile -t fields < <(rb_fields "${rec#*$'\t'}"); then
            die "journal line $line cannot be read" 1
        fi
        rb_describe "${fields[@]}" | sed 's/^/  /'
    done
    if [ -n "$RB_ESP_OLD" ]; then
        printf '  copy the installed kernels back to the old /boot and rebuild the initramfs images\n'
    fi
    printf '  restore files from the %s backups that are missing now\n' "$phase"
    if [ "$phase" = phase2 ]; then
        printf '\n%s\n' "Enrolled Secure Boot keys cannot be removed from Linux. To return to the factory keys,"
        printf '%s\n' "use \"Restore factory keys\" / \"Install default Secure Boot keys\" in the firmware later."
    else
        printf '\n%s\n' "The system upgrade done together with the EAC packages stays."
        rb_replaced_note
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
        if ! confirm "Roll back $phase now?" rollback; then
            msg "Nothing was changed."
            return 4
        fi
    fi

    act_begin "rollback-$phase"
    for rec in "${RB_RECORDS[@]}"; do
        line=${rec%%$'\t'*}
        if [ -n "${RB_UNDONE[$line]:-}" ]; then
            continue
        fi
        mapfile -t fields < <(rb_fields "${rec#*$'\t'}")
        action=${fields[0]}
        if ! rb_undo "${fields[@]}"; then
            err "undoing journal line $line ($action) failed; fix it and run rollback again (it continues here)"
            return 1
        fi
        act_note "undone $phase $line"
    done
    if [ -n "$RB_ESP_OLD" ]; then
        rb_kernels_back
    fi
    for rec in "${RB_RECORDS[@]}"; do
        mapfile -t fields < <(rb_fields "${rec#*$'\t'}")
        if [ "${fields[0]}" != backup ]; then
            continue
        fi
        case "${fields[1]}" in
            /sys/*) continue ;;
        esac
        act_restore_missing "${fields[1]}" "${fields[2]}"
    done

    if [ "$phase" = phase2 ]; then
        act_state phase 1-done
        ok "Phase 2 rolled back. Run rollback again to undo phase 1 (Secure Boot off first)."
    else
        rb_cachyos_kept
        act_remove "$EAC_CACHYOS_RECORD"
        act_remove "$EAC_ARCH_STATE_DIR/state"
        ok "Phase 1 rolled back: the system is back to its state before setup (except the upgrade)."
        rb_replaced_note
        msg "Journal and backups stay in $EAC_ARCH_STATE_DIR."
    fi
}
