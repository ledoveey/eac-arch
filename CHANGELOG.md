# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Fixed

- check / setup: after phase 1 the ESP space check still asked for room for the EAC
  kernel and initramfs, which were already on the ESP, and refused phase 2. With the EAC
  kernel installed only a reserve for updates is checked, and too little of it is a
  warning.
- setup: replacing `nvidia-open-dkms` (or the closed NVIDIA packages) failed with
  "unresolvable package conflicts", because the full upgrade made the old package an
  upgrade target too. It is now excluded from the upgrade (`--ignore`), so pacman offers to
  remove it in the same transaction that installs the precompiled modules.
- setup: moving the ESP from `/boot/efi` failed after mounting it at `/boot` when the ESP
  had been backed up before (`install: cannot stat .../backup/.../boot/vmlinuz-...`): the
  backup of `/boot` gets a numbered name (`boot.2`) and the copies now use it. A rerun
  finishes a move that stopped half way (kernel and microcode copies, presets).
- setup: the Secure Boot variables are backed up with a plain read (`cp` fails on
  efivarfs with "Illegal seek"), and any failed backup stops the run before the change.
- setup: the version pins were compared against a stale extraction of the database
  from before the sync, and refused although they matched. Pins are now checked by pacman
  against a private copy of the databases, so a refused run no longer leaves
  `/var/lib/pacman/sync` synced without an upgrade; the message says whether Arch (for
  example a lagging mirror) or CachyOS is behind.

### Added

- `eac-arch setup`, phase 1: refuses unsupported machines, asks once, then backs up,
  adds `[cachyos]` in a separate pacman config (`/etc/eac-arch/pacman.conf`) with the
  CachyOS key and IgnorePkg for AUR packages, adds IgnorePkg for the EAC packages to
  `/etc/pacman.conf`, checks the version pins after a sync, moves the ESP to `/boot`,
  installs the EAC packages in one full-upgrade transaction, installs the CachyOS-signed
  systemd-boot and the `CachyOS (EAC)` entry, verifies, and prints vendor-specific
  firmware steps (new `firmware=` quirk key). Secure Boot keys are not touched.
- `eac-arch setup`, phase 2 and finish: after the firmware visit, enrolls your own keys,
  Microsoft's and the CachyOS EAC CA with sbctl (or appends only the CA when sbctl keys
  already exist outside Setup Mode), signs the normal kernels or UKIs with `sbctl sign -s`,
  verifies db and the signatures; a third run confirms Secure Boot is enforced. Each run
  resumes from `/var/lib/eac-arch/state`.
- `eac-arch rollback`: undoes the newest setup phase from the journal in reverse order
  (restores saved files, removes new ones, runs the recorded undo commands, moves the ESP
  back and restores the kernels in the old `/boot`); resumable, refuses phase 1 while
  Secure Boot is enforced or the EAC kernel runs.
- `eac-arch update`: checks the version pins against databases synced into a private
  path, then updates Arch and the EAC packages in one `pacman -Syu` through the eac-arch
  config; waits (exit code 21) without changing anything when CachyOS is behind; copies a
  new signed systemd-boot to the ESP and verifies the EAC boot path.
- `eac-arch status`: setup phase, next step, Secure Boot state and journal size, without
  root; `--porcelain`.
- Boot entries load the CPU's microcode image (`amd-ucode.img` / `intel-ucode.img`) as the
  first initrd when it is in `/boot`; the verification checks that every initrd of the EAC
  entry exists on the ESP.
- Actions layer (`lib/actions.sh`): every system change honours `--dry-run`, is backed
  up and recorded in a journal for the later `rollback`.
- Setup tests on synthetic machines; commands go to a log instead of running.
- `eac-arch check`: read-only report and verdict covering distribution, VM, UEFI and
  Secure Boot state, enrolled keys (CachyOS EAC CA, Microsoft, dbx), vendor quirks
  (ASUS, Gigabyte, MSI), TPM 2.0 and SHA-256 PCR bank, IOMMU, ESP location and free
  space, boot loader, mkinitcpio hooks and presets, LUKS keyfiles and TPM-bound slots,
  NVIDIA generation and driver flavour, hybrid graphics, DKMS modules, pacman
  configuration, nvidia-utils/systemd version pins, AUR packages shadowed by [cachyos],
  locally built EAC packages, and an already finished migration. `--offline`,
  `--porcelain`; checks that need root are marked instead of asking for sudo.
- Scenario, unit and smoke tests that run without root or network.
- Repository skeleton: `bin/eac-arch` entry point (`check`, `setup`, `update`, `rollback`,
  `status`), shared helpers with dry-run and test injection seams,
  lint and smoke tests, README draft, GPL-3.0-or-later license.
