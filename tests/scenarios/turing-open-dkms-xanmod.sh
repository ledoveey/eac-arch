# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Turing GPU with nvidia-open-dkms building the module for linux and
# linux-xanmod (AUR kernel, not one of the known Arch kernel packages; only
# its module tree names it). Normal user.
# Expected: linux-xanmod loses its NVIDIA driver and needs consent, like
# linux-zen; linux gets nvidia-open, the EAC kernel is not listed.
scenario() {
    fx_nvidia_turing_desktop
    printf '' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q dkms 3.4.5-1 nvidia-open-dkms 620.85.02-1 nvidia-utils 620.85.02-1
    fx_file /usr/lib/modules/6.18.1-arch1-1/pkgbase linux
    fx_file /usr/lib/modules/6.18.1-xanmod1-1/pkgbase linux-xanmod
    fx_file /usr/lib/modules/7.3.7-3-cachyos-eac/pkgbase linux-cachyos-eac
}
