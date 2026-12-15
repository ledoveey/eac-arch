# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Root on ZFS booted by a ZFSBootMenu EFI image built on systemd-stub: StubInfo
# is still set after ZFSBootMenu kexecs into the real kernel. Normal user.
# Expected: ZFSBootMenu (blocker), not a unified kernel image.
scenario() {
    . "$(dirname -- "${BASH_SOURCE[0]}")/zfs-bootmenu.sh"
    scenario
    fx_efivar_blob StubInfo "$FX_LOADER" "systemd-stub 258"
}
