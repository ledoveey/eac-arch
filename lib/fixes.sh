# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Game fixes: small, optional, reversible changes for known problems after a
# working EAC setup (docs/known-issues.md).
#
#   fortnite-nvidia   Fortnite (D3D12 through vkd3d-proton) hangs on NVIDIA with
#                     Xid 109 / CTX SWITCH TIMEOUT. Disables the Vulkan
#                     extension VK_NV_raw_access_chains for vkd3d-proton in the
#                     user's systemd session environment (environment.d).
#
# The file goes into the home of the user who ran sudo ($SUDO_USER), owned by
# that user; never into root's home. Changes go through lib/actions.sh, so
# they honour --dry-run and are journaled (rollback removes them).
#
# Detection (fix_vkd3d_state) is read-only and also used by `check`.

FIX_VKD3D_EXT=VK_NV_raw_access_chains
FIX_VKD3D_REL=.config/environment.d/eac-arch-vkd3d.conf
FIX_VKD3D_MARK="# Written by eac-arch (fix fortnite-nvidia); remove with: sudo eac-arch fix remove fortnite-nvidia"
FIX_USER=""
FIX_HOME=""

fix_target_user() {
    # Sets FIX_USER and FIX_HOME: the user who ran sudo (as root), or the
    # current user. rc 1 when that would be root itself.
    local entry
    if is_root; then
        FIX_USER=${SUDO_USER:-}
    else
        FIX_USER=$(cmd_output id -un 2>/dev/null || true)
    fi
    if [ -z "$FIX_USER" ] || [ "$FIX_USER" = root ]; then
        return 1
    fi
    entry=$(cmd_output getent passwd "$FIX_USER" 2>/dev/null || true)
    FIX_HOME=$(cut -d: -f6 <<< "$entry")
    case "$FIX_HOME" in
        /root|/|'') return 1 ;;
    esac
}

fix_vkd3d_state() {
    # fix_vkd3d_state <home>: applied (our file) | elsewhere (another
    # environment.d file already disables the extension) | conflict (another
    # file sets VKD3D_DISABLE_EXTENSIONS without it) | missing.
    local f line own state=missing
    own="$1/$FIX_VKD3D_REL"
    if sys_readable "$own"; then
        if [ -f "$(sysfile "$own")" ]; then
            printf 'applied'
            return 0
        fi
    fi
    for f in "$(sysfile "$1/.config/environment.d")"/*.conf "$(sysfile /etc/environment.d)"/*.conf; do
        if [ ! -f "$f" ]; then
            continue
        fi
        line=$(grep -E '^[[:space:]]*VKD3D_DISABLE_EXTENSIONS=' "$f" | tail -n1 || true)
        if [ -z "$line" ]; then
            continue
        fi
        case "$line" in
            *"$FIX_VKD3D_EXT"*) printf 'elsewhere'; return 0 ;;
            *) state=conflict ;;
        esac
    done
    printf '%s' "$state"
}

detect_fixes() {
    # Findings for `check` (area gpu): only with an NVIDIA GPU.
    local state
    if [ "${GPU_NVIDIA:-0}" -ne 1 ]; then
        return 0
    fi
    if ! fix_target_user; then
        return 0
    fi
    state=$(fix_vkd3d_state "$FIX_HOME")
    case "$state" in
        applied|elsewhere)
            add_finding ok gpu fix.fortnite-nvidia "Fortnite workaround for NVIDIA (VKD3D_DISABLE_EXTENSIONS) is set for $FIX_USER" ;;
        conflict)
            add_finding info gpu fix.fortnite-nvidia "VKD3D_DISABLE_EXTENSIONS is set for $FIX_USER without $FIX_VKD3D_EXT" \
                "If Fortnite hangs with Xid 109, add $FIX_VKD3D_EXT to it (docs/known-issues.md)." ;;
        *)
            add_finding info gpu fix.fortnite-nvidia "Fortnite on NVIDIA can hang with Xid 109 (vkd3d-proton, $FIX_VKD3D_EXT)" \
                "Workaround: sudo eac-arch fix apply fortnite-nvidia (docs/known-issues.md)." ;;
    esac
}

fix_vkd3d_apply() {
    # Writes the environment.d file for FIX_USER, owned by FIX_USER.
    # Assumes fix_target_user succeeded and the state is "missing".
    local file d created=()
    file="$FIX_HOME/$FIX_VKD3D_REL"
    d=$(dirname -- "$file")
    while [ ! -d "$(sysfile "$d")" ]; do
        created=("$d" "${created[@]}")
        d=$(dirname -- "$d")
    done
    printf '%s\n%s\n%s=%s\n' "$FIX_VKD3D_MARK" \
        "# Fortnite hangs on NVIDIA (Xid 109); see docs/known-issues.md in eac-arch." \
        VKD3D_DISABLE_EXTENSIONS "$FIX_VKD3D_EXT" | act_write "$file" 644
    for d in "${created[@]}"; do
        act_run - chown "$FIX_USER:" "$d"
    done
    act_run - chown "$FIX_USER:" "$file"
    ok "Written: $file (for $FIX_USER). It takes effect after you log out and back in."
}

fix_vkd3d_remove() {
    local file
    file="$FIX_HOME/$FIX_VKD3D_REL"
    if [ ! -f "$(sysfile "$file")" ]; then
        ok "Not applied for $FIX_USER; nothing to remove."
        return 0
    fi
    if ! grep -qxF -- "$FIX_VKD3D_MARK" "$(sysfile "$file")"; then
        err "$file was not written by eac-arch; left as it is."
        return 1
    fi
    act_remove "$file"
    ok "Removed. Log out and back in to drop the variable from your session."
}

fix_offer() {
    # fix_offer: at the end of setup. Asks once; never fails setup.
    local answer=""
    if [ "${GPU_NVIDIA:-0}" -ne 1 ]; then
        return 0
    fi
    if ! fix_target_user; then
        return 0
    fi
    if [ "$(fix_vkd3d_state "$FIX_HOME")" != missing ]; then
        return 0
    fi
    printf '\nOptional: Fortnite can hang on NVIDIA (Xid 109) through a vkd3d-proton extension.\n'
    printf 'The workaround sets VKD3D_DISABLE_EXTENSIONS=%s for %s\n' "$FIX_VKD3D_EXT" "$FIX_USER"
    printf '(file %s, after the next login; docs/known-issues.md).\n' "$FIX_HOME/$FIX_VKD3D_REL"
    if [ "$EAC_ARCH_DRY_RUN" -eq 1 ]; then
        fix_vkd3d_apply
        return 0
    fi
    printf 'Apply the Fortnite workaround for NVIDIA? [y/N]: '
    if read -r answer; then
        :
    fi
    case "$answer" in
        y|Y|yes|YES) fix_vkd3d_apply ;;
        *) msg "Skipped. Later: sudo eac-arch fix apply fortnite-nvidia" ;;
    esac
}

fix_usage() {
    cat <<'EOF'
Usage: eac-arch [--dry-run] fix list
       eac-arch [--dry-run] fix apply  <name> [-y]
       eac-arch [--dry-run] fix remove <name>

Optional fixes for known game problems (docs/known-issues.md):

  fortnite-nvidia   Fortnite (Performance mode, D3D12) hangs on NVIDIA with Xid 109.
                    Sets VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains in
                    ~/.config/environment.d for the user who runs sudo; effective
                    after the next login.

apply and remove need sudo; the file belongs to you, not to root.
EOF
}

cmd_fix() {
    local action="" name="" yes=0 state answer=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run) EAC_ARCH_DRY_RUN=1 ;;
            -y|--yes) yes=1 ;;
            -h|--help) fix_usage; return 0 ;;
            -*) err "fix: unknown option: $1"; fix_usage >&2; return 2 ;;
            *)
                if [ -z "$action" ]; then
                    action=$1
                elif [ -z "$name" ]; then
                    name=$1
                else
                    err "fix: too many arguments"; fix_usage >&2; return 2
                fi ;;
        esac
        shift
    done
    case "$action" in
        list) ;;
        apply|remove)
            if [ "$name" != fortnite-nvidia ]; then
                err "fix: unknown fix '${name}'"; fix_usage >&2; return 2
            fi
            if ! is_root; then
                if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
                    err "Run it with sudo: sudo eac-arch fix $action $name (the file is still yours)"
                    return 1
                fi
            fi ;;
        *) fix_usage >&2; return 2 ;;
    esac
    if ! fix_target_user; then
        err "Cannot tell which user to apply it for: run it with sudo from your own account, not as root."
        return 1
    fi
    state=$(fix_vkd3d_state "$FIX_HOME")

    case "$action" in
        list)
            printf 'fortnite-nvidia\t%s\t(for %s)\n' "$state" "$FIX_USER" ;;
        apply)
            case "$state" in
                applied|elsewhere) ok "Already applied for $FIX_USER."; return 0 ;;
                conflict)
                    err "VKD3D_DISABLE_EXTENSIONS is already set in an environment.d file for $FIX_USER."
                    msg "Add $FIX_VKD3D_EXT to that value yourself; eac-arch does not edit your files."
                    return 1 ;;
            esac
            if [ "$yes" -eq 0 ]; then
                if [ "$EAC_ARCH_DRY_RUN" -eq 0 ]; then
                    printf 'Set VKD3D_DISABLE_EXTENSIONS=%s for %s? [y/N]: ' "$FIX_VKD3D_EXT" "$FIX_USER"
                    if read -r answer; then
                        :
                    fi
                    case "$answer" in
                        y|Y|yes|YES) ;;
                        *) msg "Nothing was changed."; return 4 ;;
                    esac
                fi
            fi
            act_begin fix
            fix_vkd3d_apply ;;
        remove)
            act_begin fix
            fix_vkd3d_remove ;;
    esac
}
