# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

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
