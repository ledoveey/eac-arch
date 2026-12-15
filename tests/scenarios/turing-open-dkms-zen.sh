# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Turing GPU with nvidia-open-dkms building the module for linux and
# linux-zen. Normal user.
# Expected: setup replaces nvidia-open-dkms with nvidia-open (a change);
# linux-zen has no precompiled module and loses its NVIDIA driver, which
# needs consent, as on the 580xx path.
scenario() {
    fx_nvidia_turing_desktop
    printf '' | fx_cmd 0 pacman -Qqm
    fx_zfs_pacman_q dkms 3.4.5-1 nvidia-open-dkms 620.85.02-1 nvidia-utils 620.85.02-1 linux-zen 6.18.1.zen1-1
}
