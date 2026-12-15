# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

> **Testing status.** The ZFS, r8125 and NVIDIA 580xx handling below was only tested on
> simulated machines (the synthetic test suite), not on real hardware. The Turing + 580xx
> path (a Turing or newer GPU on `nvidia-580xx-dkms` / `nvidia-580xx-open-dkms`: driver
> 580 swapped for the current 620 branch, including `nvidia-580xx-utils`,
> `lib32-nvidia-580xx-utils`, `opencl-nvidia-580xx`, `lib32-opencl-nvidia-580xx`,
> `nvidia-580xx-settings` and `libxnvctrl-580xx`) is **untested on real hardware**. The
> same holds for the record of packages installed from `[cachyos]` (and its inference for
> older setups), update replacing a reinstalled `nvidia-open-dkms`, rollback keeping the
> NVIDIA user space (`pacman -D`), and the new refusals for Maxwell to Volta on the
> current NVIDIA branch and for 580xx paths with `[multilib]` disabled.

### Changed

- **Behavior change: setup and update can now stop and ask for consent.** On machines
  where any installed kernel would lose its NVIDIA driver when the NVIDIA DKMS package is
  replaced, setup (and update, when it replaces a 580xx DKMS package) changes nothing
  until you consent: type `accept` at the prompt, or pass
  `--accept-kernels-without-nvidia`. This includes plain `nvidia-open-dkms` users on
  Turing and newer with an extra kernel such as `linux-zen`, which previously got only a
  warning. Non-interactive runs (no terminal) without the flag now **exit with code `7`**
  and change nothing; scripts and automation that run `eac-arch setup` or `update` must
  add the flag. Declining at the prompt exits with code `4`.
- When replacing an NVIDIA DKMS package leaves kernels without the NVIDIA driver
  (Maxwell to Volta: every Arch kernel; Turing and newer: every kernel but `linux` and
  `linux-lts`, for example `linux-zen`), setup no longer only warns and continues: it
  lists those kernels and asks you to type `accept` before changing anything (any other
  answer: exit code `4`). Without a terminal it stops with the new exit code `7` and
  changes nothing, unless `--accept-kernels-without-nvidia` is given. update applies the
  same rule when it replaces a 580xx DKMS package. `--dry-run` says that consent would be
  required.
- `update` can now exit with code `20` (nothing changed) when the installed NVIDIA driver
  is one setup would refuse, for example the current branch on a Maxwell to Volta GPU or a
  580xx swap that needs a disabled `[multilib]`.
- setup marks the NVIDIA user-space packages it keeps and that were installed as
  dependencies (for example `nvidia-580xx-utils` next to the replaced
  `nvidia-580xx-dkms`) as explicitly installed (`pacman -D --asexplicit`, journaled);
  rollback restores the install reason.
- Packages that setup installed from `[cachyos]` besides the EAC packages are listed in
  the eac-arch `IgnorePkg` block of `/etc/pacman.conf` too, so AUR helpers leave them
  alone like the EAC packages.
- `check` reports those kernels in one line of the new level `consent` (`[ASK!]`, porcelain
  `consent<TAB>gpu<TAB>nvidia.kernels-without-nvidia`) that names the kernels and the flag,
  instead of one `nvidia.no-precompiled.<kernel>` warning per kernel. The verdict and exit
  code are unchanged (ready with changes, `10`).

### Fixed

- ZFS was only detected through DKMS (#1). A prebuilt module (`zfs-linux`,
  `zfs-linux-lts` from archzfs or the AUR) went unnoticed, and setup never installed
  `linux-cachyos-eac-zfs` at all, which could leave a ZFS-root system unable to boot the
  EAC kernel. ZFS now counts as in use when any `zfs*` package is installed, the `zfs`
  module is loaded, `zpool` lists a pool (only run when `/dev/zfs` exists, so it never
  loads the module) or `/` is a ZFS dataset.
- setup and update install `linux-cachyos-eac-zfs` whenever ZFS is in use, and stop
  before installing anything when `[cachyos]` lacks it or its `zfs-utils` pin does not
  match the installed `zfs-utils`. `check` reports the same as a blocker.
- The setup plan (also in `--dry-run`) shows a ZFS notice with the signals that fired
  and the module package.
- ZFSBootMenu is recognized as a boot loader (refused), and with root on ZFS but no
  mounted ESP, `check` explains what eac-arch can and cannot do there instead of asking
  for root to identify the boot loader.
- check said `linux-cachyos-eac-r8125` would be installed with the EAC kernel when
  `/var/lib/dkms/r8125` existed, but setup and update never installed it, so a Realtek
  RTL8125 relying on the out-of-tree `r8125` driver could leave the EAC boot without wired
  network. r8125 now counts as in use when an r8125 package is installed (`r8125`,
  `r8125-dkms`, `linux-*-r8125`), `/var/lib/dkms/r8125` exists or the `r8125` module is
  loaded. An RTL8125 driven by the in-kernel `r8169` needs nothing and is only noted.
- setup and update install `linux-cachyos-eac-r8125` whenever r8125 is in use, and stop
  before installing anything (exit code 21) when `[cachyos]` lacks it. `check` reports the
  same as a blocker. The setup plan shows an r8125 notice with the signals that fired, the
  module package and a warning that networking may be lost without it.
- setup installed `linux-cachyos-eac-nvidia-580xx` for Maxwell to Volta GPUs, but nothing
  verified it. `check` now reports a blocker when `[cachyos]` lacks it, and checks its
  `nvidia-580xx-utils` pin: against `[extra]` if Arch provides that package (a mismatch is
  a warning, as for `nvidia-utils`), otherwise against the installed `nvidia-580xx-utils`
  from the AUR (a mismatch is a blocker). check also lists the module as missing when the
  EAC packages are only partly installed. setup and update re-check both against fresh
  databases and stop before installing anything (exit code 21).
- The `IgnorePkg` block in `/etc/pacman.conf` did not list `linux-cachyos-eac-zfs` and
  `linux-cachyos-eac-r8125`, so an AUR helper could replace them with unsigned AUR builds.
  Both are listed now. setup and update replace a block written by an older version with
  the current one, write nothing when it is already current and never add a block that is
  not there.
- On Maxwell to Volta GPUs with `nvidia-580xx-dkms` installed, setup's pacman transaction
  would fail: `nvidia-580xx-dkms` conflicts with `NVIDIA-MODULE`, which
  `linux-cachyos-eac-nvidia-580xx` provides. setup now replaces it in the same
  transaction, as it does with `nvidia-open-dkms` on Turing (pacman asks; answer y), and
  update does the same when `nvidia-580xx-dkms` was installed again after setup and took
  the module's place. `nvidia-580xx-utils` stays; its pin is checked as before. `check`
  reports the replacement as a change instead of an "untested" warning. The setup plan,
  also in `--dry-run`, shows the replacement.
- `nvidia-580xx-open-dkms` was not detected at all. It conflicts with `NVIDIA-MODULE`
  like `nvidia-580xx-dkms` (and with `nvidia-open`, `nvidia-open-dkms`), so it is now
  detected and replaced the same way, by setup and by update.
- On Turing and newer GPUs with `nvidia-580xx-dkms` or `nvidia-580xx-open-dkms`, check
  only warned "untested" and setup's transaction would fail on the same conflict with
  `linux-cachyos-eac-nvidia-open`. setup now replaces them in the same transaction like
  `nvidia-open-dkms` (with `nvidia-open` / `nvidia-open-lts` for `linux` / `linux-lts`).
  `linux-cachyos-eac-nvidia-open` pins the current `nvidia-utils`, which conflicts with
  `nvidia-580xx-utils`, so the installed 580xx user-space packages (`nvidia-580xx-utils`,
  `lib32-nvidia-580xx-utils`, `opencl-nvidia-580xx`, `lib32-opencl-nvidia-580xx`,
  `nvidia-580xx-settings`, `libxnvctrl-580xx`) are replaced by their current
  counterparts in the same transaction. Rollback leaves the new driver packages alone.
- The `nvidia-open-dkms` change listed every installed kernel as getting a precompiled
  module; only `linux` and `linux-lts` do.
- The consent for kernels that lose their NVIDIA driver also covers kernels that are not
  Arch kernel packages (for example `linux-xanmod` or `linux-cachyos` from the AUR): they
  are found through their module trees (`/usr/lib/modules/*/pkgbase`).
- ZFSBootMenu images built on systemd-stub were reported as a unified kernel image
  (StubInfo stays set after ZFSBootMenu boots the real kernel); they are refused as
  ZFSBootMenu now.
- An eac-arch `IgnorePkg` block without its end marker (edited by hand) made setup and
  update drop every line after it from the generated pacman configs, the repositories
  included. Both now stop and change nothing (setup: exit code `20`, update: `1`).
- update rewrote the `IgnorePkg` block in `/etc/pacman.conf` even when it then stopped for
  the version pins (exit code `21`, "nothing changed"); it now does so only after the
  pins fit.
- After setup replaced a 580xx DKMS package, `check` warned that the EAC boot would use
  nouveau; it now notes that only the EAC boot has the NVIDIA driver.

- On Maxwell to Volta GPUs without `nvidia-580xx-utils`, setup installed it (with
  `opencl-nvidia-580xx` and the `lib32-` packages) from `[cachyos]` along with the EAC
  580xx module. Those packages are foreign to `/etc/pacman.conf`, so the eac-arch config
  ignored them like AUR packages, and every later update stopped on the
  `nvidia-580xx-utils` pin once CachyOS moved on. setup and update now record what they
  installed from `[cachyos]` (`/var/lib/eac-arch/cachyos-packages`, written atomically,
  root only); update upgrades recorded packages from `[cachyos]` with the module and
  checks the pin against the `[cachyos]` build; rollback removes them in the same
  `pacman -Rns`, except those other installed packages still need (it names them). For
  machines set up before, update infers the record only for packages the installed EAC
  packages depend on in `[cachyos]`, installed with a verified signature, built by the
  `[cachyos]` packager and at the `[cachyos]` version, and explains how to record others
  (no record is written until then); local (AUR) builds never count, also when a recorded
  package was rebuilt from the AUR later.
  `check` no longer reports such a package as an AUR pin mismatch (blocker) or as an AUR
  package that also exists in `[cachyos]`.
- On Maxwell to Volta GPUs with the current NVIDIA branch (`nvidia-utils` with
  `nvidia-dkms`, `nvidia-open`, ...), check reported an "untested combination" (or even a
  replaceable `nvidia-open-dkms`) and setup's transaction then failed in phase 1:
  `linux-cachyos-eac-nvidia-580xx` needs `nvidia-580xx-utils`, which conflicts with
  `nvidia-utils`. The current branch no longer supports these GPUs and `nvidia-dkms` is
  gone from `[extra]`, so there is no unambiguous replacement: check now reports a blocker
  telling you to switch to the 580xx branch first, and setup and update refuse before
  changing anything.
- When `nvidia-open-dkms` (or another NVIDIA DKMS package) was installed again after
  setup on a Turing or newer GPU, it took the place of `linux-cachyos-eac-nvidia-open` and
  update only ran a plain upgrade, leaving the EAC boot without its NVIDIA module. update
  now brings the module back and replaces the DKMS package in the same transaction, with
  the same plan and consent as setup.
- Rollback could remove `nvidia-580xx-utils` (and other NVIDIA user space) with
  `pacman -Rns` of the EAC packages when it had been installed as a dependency of the
  replaced DKMS package, leaving no driver stack from before setup. It now stays, and
  rollback names the packages setup replaced so you can reinstall them. If setup's
  transaction is declined, the install reasons are restored right away; rollback only
  restores them for packages still installed.
- The Turing 580xx swap replaces `lib32-nvidia-580xx-utils` / `lib32-opencl-nvidia-580xx`
  with packages that only `[multilib]` has; with `[multilib]` disabled, check said ready and
  setup's transaction failed half way. check now reports a blocker, and setup and update
  refuse before changing anything. The same applies on Maxwell to Volta when
  `nvidia-580xx-utils` would come from `[cachyos]` (it depends on its `lib32-` packages):
  check reports a blocker, and setup and update stop at the version pins before installing
  anything.

### Added

- `--accept-kernels-without-nvidia` for `setup` and `update`, and exit code `7` (consent
  needed) for both.
- The README notes that `dkms` stays installed after the replacement and can be removed
  by hand if nothing else uses it.

## [0.1.1] - 2026-12-07

### Added

- `eac-arch fix`: optional, reversible game fixes. `fortnite-nvidia` works around
  Fortnite (Performance mode, D3D12 through vkd3d-proton) hanging on NVIDIA with Xid 109 /
  CTX SWITCH TIMEOUT, by setting `VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains` in
  `~/.config/environment.d` for the user who ran sudo (owned by that user, never root's
  home). Journaled; `fix remove` and rollback of phase 2 remove it. An existing
  `VKD3D_DISABLE_EXTENSIONS` setting is never overridden.
- The final `setup` run offers the fix when it finds an NVIDIA GPU; `check` reports
  whether it is applied.
- `docs/known-issues.md`.

## [0.1.0] - 2026-12-07

First public version. The full migration has been done on one real machine; see
"Tested" in the README.

### Added

- `eac-arch check`: read-only report and verdict covering distribution, VM, UEFI and
  Secure Boot state, enrolled keys (CachyOS EAC CA, Microsoft, dbx), vendor quirks,
  TPM 2.0 and SHA-256 PCR bank, IOMMU, ESP location and free space, boot loader,
  mkinitcpio hooks and presets, LUKS keyfiles and TPM-bound slots, NVIDIA generation and
  driver flavour, hybrid graphics, DKMS modules, pacman configuration,
  nvidia-utils/systemd version pins, AUR packages shadowed by [cachyos], locally built EAC
  packages, and an already finished migration. `--offline`, `--porcelain`; checks that
  need root are marked instead of asking for sudo.
- `eac-arch setup`, run once per stage and resuming from `/var/lib/eac-arch/state`:
  - phase 1: backups; `[cachyos]` in a separate pacman config with the CachyOS key and
    IgnorePkg for AUR packages; IgnorePkg for the EAC packages in `/etc/pacman.conf`;
    version pins checked by pacman against private database copies (says whether Arch or
    CachyOS is behind); the ESP moved from `/efi` or `/boot/efi` to `/boot` (an
    interrupted move is finished by the next run); the EAC packages in one full-upgrade
    transaction that also replaces `nvidia-open-dkms` or the closed NVIDIA packages; the
    CachyOS-signed systemd-boot, the `CachyOS (EAC)` entry with CPU microcode, entries
    for normal kernels; verification; vendor firmware steps;
  - phase 2: own keys + Microsoft + CachyOS EAC CA enrolled with sbctl (or only the CA
    appended when sbctl keys already exist), normal kernels or UKIs signed with
    `sbctl sign -s`, verification;
  - a final run that confirms Secure Boot is enforced.
- `eac-arch play`: one-shot reboot into the EAC entry, after checking that setup is
  complete, Secure Boot is enforced and the entry exists.
- `eac-arch update`: checks the pins against private database copies, then one
  `pacman -Syu` for Arch and the EAC packages; waits (exit code 21) without changing
  anything when they do not fit; copies a new signed systemd-boot to the ESP.
- `eac-arch rollback`: undoes the newest setup phase from the journal, resumable; refuses
  phase 1 while Secure Boot is enforced or the EAC kernel runs.
- `eac-arch status`: setup phase, next step, Secure Boot state, without root.
- Actions layer: every system change honours `--dry-run`, is backed up and journaled.
- Firmware quirks for ASUS, Gigabyte, Lenovo and MSI.
- `make install` / `make uninstall` (`PREFIX`, `DESTDIR`).
- Tests on synthetic machines (no root, no network, no real system data) and a GitHub
  Actions workflow that runs them with shellcheck in an Arch Linux container.

[Unreleased]: https://github.com/ledoveey/eac-arch/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/ledoveey/eac-arch/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/ledoveey/eac-arch/releases/tag/v0.1.0
