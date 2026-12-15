# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# The actions layer: every change `setup` makes to the system goes through
# one of the act_* functions below. They
#   - honour --dry-run (print the change, do nothing, write no journal),
#   - write every file under EAC_ARCH_SYSROOT (empty on a real system), so
#     tests run against a fake root,
#   - append one line per change to the journal, so `rollback` can undo the
#     migration later.
#
# Journal: $EAC_ARCH_STATE_DIR/journal, one tab-separated record per line:
#   <UTC time> <phase> <action> <arg>...
# Arguments are shell-quoted with printf %q, so a record never contains a
# raw tab or newline. Actions and their arguments:
#   backup   <path> <copy>          file or directory saved before any change
#   write    <path> <copy|->        file replaced (copy of the old one) or new (-)
#   mkdir    <path>                 directory created
#   copy     <src> <dst> <copy|->   file copied over <dst> (old <dst> saved) or new
#   run      <undo|-> <cmd>...      command run; <undo> is a command line that
#                                   reverts it, or - when it cannot be undone
#                                   automatically
#   note     <text>                 informational
#
# Commands: act_run executes them, unless EAC_ARCH_CMD_LOG is set; then the
# command line is appended to that file instead (tests; EAC_ARCH_CMD_FAIL, a
# glob, makes matching logged commands fail). With a sysroot set
# and no command log, act_run refuses, so a test can never run pacman or
# bootctl against the real system by accident.

EAC_ARCH_STATE_DIR="${EAC_ARCH_STATE_DIR:-/var/lib/eac-arch}"
EAC_ARCH_CMD_LOG="${EAC_ARCH_CMD_LOG:-}"
ACT_PHASE=""
ACT_BACKUP_DIR=""
ACT_LAST_COPY=""
ACT_PLANNED=""   # dry run: files act_copy would create, one per line
                 # (act_write usually runs in a pipeline subshell, so it
                 # cannot record here)

_act_quote() {
    # _act_quote <arg>...: tab-separated, each argument %q-quoted.
    local a out=""
    for a in "$@"; do
        out="$out"$'\t'"$(printf '%q' "$a")"
    done
    printf '%s' "${out#$'\t'}"
}

_act_cmdline() {
    # _act_cmdline <cmd> [args...]: one shell-quoted command line.
    local out
    out=$(printf '%q ' "$@")
    printf '%s' "${out% }"
}

_act_dry() {
    printf '%s %s\n' "$(_c '1;36' '[dry-run]')" "$*"
}

act_journal() {
    # act_journal <action> <arg>...
    local j
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        return 0
    fi
    j=$(sysfile "$EAC_ARCH_STATE_DIR/journal")
    mkdir -p -- "$(dirname -- "$j")"
    printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${ACT_PHASE:--}" "$(_act_quote "$@")" >> "$j"
}

act_begin() {
    # act_begin <phase>: start a phase; creates the backup directory.
    ACT_PHASE=$1
    ACT_BACKUP_DIR="$EAC_ARCH_STATE_DIR/backup/$1-$(date -u +%Y%m%dT%H%M%SZ)"
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        return 0
    fi
    mkdir -p -- "$(sysfile "$ACT_BACKUP_DIR")"
    # State and journal are readable (eac-arch status works without root);
    # the backups are root only.
    chmod 755 -- "$(sysfile "$EAC_ARCH_STATE_DIR")"
    chmod 700 -- "$(sysfile "$EAC_ARCH_STATE_DIR/backup")"
    act_journal note "begin phase $1, backups in $ACT_BACKUP_DIR"
}

_act_save() {
    # _act_save </path>: copy an existing file or directory into the backup
    # directory, keeping its absolute path below it. Prints the copy's path.
    # A path saved twice in one phase gets a numbered second copy, so the
    # first copy always holds the original.
    local src dst n=1
    src=$(sysfile "$1")
    dst="$ACT_BACKUP_DIR$1"
    while [ -e "$(sysfile "$dst")" ]; do
        n=$((n + 1))
        dst="$ACT_BACKUP_DIR$1.$n"
    done
    mkdir -p -- "$(dirname -- "$(sysfile "$dst")")"
    case "$1" in
        /sys/*)
            # efivarfs (and sysfs) files cannot be copied with cp: it probes
            # them with lseek, which fails with "Illegal seek". A plain read
            # works; the attribute bytes come along, as efi-readvar needs.
            if ! cat -- "$src" > "$(sysfile "$dst")"; then
                rm -f -- "$(sysfile "$dst")"
                return 1
            fi
            if [ ! -s "$(sysfile "$dst")" ]; then
                if [ -s "$src" ]; then
                    return 1
                fi
            fi ;;
        *)
            # --one-file-system: a backup of /boot never descends into an
            # ESP mounted at /boot/efi.
            if ! cp -a --one-file-system -- "$src" "$(sysfile "$dst")"; then
                return 1
            fi ;;
    esac
    printf '%s' "$dst"
}

_act_save_or_die() {
    # _act_save_or_die </path>: _act_save, or stop the whole run. A change
    # without its backup is never made.
    local copy
    if ! copy=$(_act_save "$1"); then
        die "could not back up $1; stopped before changing it (backups so far: $ACT_BACKUP_DIR)" 1
    fi
    printf '%s' "$copy"
}

act_backup() {
    # act_backup </path>: save a file or directory before changing anything.
    # Missing paths are skipped silently (nothing to restore). Sets
    # ACT_LAST_COPY to where the copy went: not always $ACT_BACKUP_DIR</path>,
    # because a path below an earlier backup gets a numbered name.
    local copy
    ACT_LAST_COPY=""
    if [ ! -e "$(sysfile "$1")" ]; then
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "back up $1"
        ACT_LAST_COPY="$ACT_BACKUP_DIR$1"
        return 0
    fi
    copy=$(_act_save_or_die "$1") || exit 1
    act_journal backup "$1" "$copy"
    ACT_LAST_COPY=$copy
}

_act_mkparents() {
    # _act_mkparents </path>: create the missing parent directories of a
    # path, top down, each with a journal entry (so rollback removes them).
    local d=$1 missing=()
    d=$(dirname -- "$d")
    while [ ! -d "$(sysfile "$d")" ]; do
        missing=("$d" "${missing[@]}")
        d=$(dirname -- "$d")
    done
    for d in "${missing[@]}"; do
        mkdir -m 755 -- "$(sysfile "$d")"
        act_journal mkdir "$d"
    done
}

act_mkdir() {
    # act_mkdir </path> [mode]
    if [ -d "$(sysfile "$1")" ]; then
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "mkdir $1"
        return 0
    fi
    _act_mkparents "$1"
    mkdir -m "${2:-755}" -- "$(sysfile "$1")"
    act_journal mkdir "$1"
}

act_write() {
    # act_write </path> <mode> < content: replace or create a file. An
    # unchanged file is left alone (no journal entry). The new content is
    # written next to the target and renamed over it.
    local f mode=$2 tmp copy=-
    f=$(sysfile "$1")
    tmp=$(mktemp "${TMPDIR:-/tmp}/eac-arch-write.XXXXXX")
    cat > "$tmp"
    if [ -f "$f" ]; then
        if cmp -s -- "$tmp" "$f"; then
            rm -f -- "$tmp"
            return 0
        fi
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        if [ -f "$f" ]; then
            _act_dry "rewrite $1:"
            diff -u --label "$1" --label "$1 (new)" -- "$f" "$tmp" | sed 's/^/    /' || true
        else
            _act_dry "create $1:"
            sed 's/^/    /' "$tmp"
        fi
        rm -f -- "$tmp"
        return 0
    fi
    if [ -e "$f" ]; then
        copy=$(_act_save_or_die "$1") || exit 1
    fi
    _act_mkparents "$1"
    install -m "$mode" -- "$tmp" "$f.eac-arch-new"
    rm -f -- "$tmp"
    mv -f -- "$f.eac-arch-new" "$f"
    act_journal write "$1" "$copy"
}

act_copy() {
    # act_copy </src> </dst> <mode>: copy a file (both paths below the sysroot).
    # An identical target is left alone.
    local s d copy=-
    s=$(sysfile "$1")
    d=$(sysfile "$2")
    if [ -f "$d" ]; then
        if cmp -s -- "$s" "$d"; then
            return 0
        fi
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "copy $1 -> $2"
        ACT_PLANNED+="$2"$'\n'
        return 0
    fi
    if [ -e "$d" ]; then
        copy=$(_act_save_or_die "$2") || exit 1
    fi
    _act_mkparents "$2"
    install -m "$3" -- "$s" "$d"
    act_journal copy "$1" "$2" "$copy"
}

act_run() {
    # act_run <undo|-> <cmd> [args...]: run a command that changes the system.
    # <undo> is a shell command line that reverts it, recorded for rollback.
    local undo=$1 rc=0
    shift
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "$(_act_cmdline "$@")"
        return 0
    fi
    if [ -n "$EAC_ARCH_CMD_LOG" ]; then
        printf '%s\n' "$(_act_cmdline "$@")" >> "$EAC_ARCH_CMD_LOG"
        # Tests: a logged command whose line matches the glob in
        # EAC_ARCH_CMD_FAIL fails (rc 1), as when the user declines.
        if [ -n "${EAC_ARCH_CMD_FAIL:-}" ]; then
            # shellcheck disable=SC2053
            if [[ "$(_act_cmdline "$@")" == $EAC_ARCH_CMD_FAIL ]]; then
                rc=1
            fi
        fi
    elif [ -n "$EAC_ARCH_SYSROOT" ]; then
        die "internal: refusing to run '$1' with a sysroot set and no command log"
    else
        "$@" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        act_journal note "failed (rc $rc): $(_act_cmdline "$@")"
        return "$rc"
    fi
    act_journal run "$undo" "$@"
}

act_remove() {
    # act_remove </path>: remove a file that setup created (saved first).
    local copy
    if [ ! -e "$(sysfile "$1")" ]; then
        return 0
    fi
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        _act_dry "remove $1"
        return 0
    fi
    copy=$(_act_save_or_die "$1") || exit 1
    rm -f -- "$(sysfile "$1")"
    act_journal remove "$1" "$copy"
}

act_file_exists() {
    # act_file_exists </path>: the file exists, or (dry run) an earlier step
    # of this run would have created it. Keeps later decisions of a dry run
    # the same as in the real run.
    if [ -f "$(sysfile "$1")" ]; then
        return 0
    fi
    case $'\n'"$ACT_PLANNED" in
        *$'\n'"$1"$'\n'*) return 0 ;;
    esac
    return 1
}

act_note() {
    act_journal note "$*"
}

act_state() {
    # act_state <key> <value>: persistent setup state ($EAC_ARCH_STATE_DIR/state).
    local f cur
    f="$EAC_ARCH_STATE_DIR/state"
    cur=$(sys_cat "$f" 2>/dev/null || true)
    {
        if [ -n "$cur" ]; then
            grep -v "^$1=" <<< "$cur" || true
        fi
        printf '%s=%s\n' "$1" "$2"
    } | act_write "$f" 644
}

state_get() {
    # state_get <key>: value from the setup state, or nothing.
    local cur
    cur=$(sys_cat "$EAC_ARCH_STATE_DIR/state" 2>/dev/null || true)
    sed -n "s/^$1=//p" <<< "$cur" | tail -n1
}
