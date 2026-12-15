# eac-arch

Run games protected by **Easy Anti-Cheat Linux v2** on **plain Arch Linux**, using the
signed EAC kernel and boot loader that CachyOS publishes, without turning your system
into CachyOS.

> [!WARNING]
> **Early beta (0.1.1), tested on one machine.** The full migration, including Fortnite
> running with Easy Anti-Cheat in the EAC boot, has been done on one laptop (see
> [Tested](#tested)). `update` and `rollback` have not run on real hardware yet, and every
> other path is covered only by tests on synthetic machines. `setup` changes your boot
> chain and Secure Boot keys: **have a backup and a USB stick with the Arch ISO** before
> you start, and read [Disclaimer](#disclaimer).
>
> Please report what happens on your machine, working or not: open an issue with the output
> of `eac-arch check` (remove the board model line if you prefer).
>
> `eac-arch check`, `eac-arch status` and every `--dry-run` are read-only.

## Install

Run it from a checkout, or install it (`/usr/bin/eac-arch`, libraries in
`/usr/lib/eac-arch`; `PREFIX=/usr/local` works too):

```sh
git clone https://github.com/ledoveey/eac-arch.git && cd eac-arch
sudo make install               # sudo make uninstall removes it again
```

The examples below use `bin/eac-arch` from the checkout; installed, it is `eac-arch`.
Runtime needs: bash, coreutils, pacman, systemd (bootctl, systemctl), efibootmgr,
util-linux, libarchive (bsdtar) and curl; setup installs sbctl, sbsigntools and tpm2-tools.

## Try the check

```sh
bin/eac-arch check              # read-only; downloads package databases to a temp dir
bin/eac-arch check --offline    # no network; uses local database copies, if any
sudo bin/eac-arch check         # optional: also reads what only root can; never downloads as root
```

Exit code: `0` ready or already set up, `10` ready with changes, `20` unsupported.
`--porcelain` prints one `level<TAB>area<TAB>id` line per finding for scripts.
An `[ASK!]` line (level `consent`) means that setup needs your explicit consent before it
changes anything, see [Kernels that lose the NVIDIA driver](#kernels-that-lose-the-nvidia-driver).

## Setup

```sh
bin/eac-arch --dry-run setup    # the plan of the next run: every file diff and command
sudo bin/eac-arch setup         # asks once, then runs; run it again after each reboot
```

`setup` remembers where it stopped (`/var/lib/eac-arch/state`) and continues there:

1. **First run** (type `setup` to confirm). Refuses machines that `check` marks
   unsupported, then: backups to `/var/lib/eac-arch/backup/`, `[cachyos]` in
   `/etc/eac-arch/pacman.conf`, the CachyOS key, a version-pin check against a private
   copy of the package databases (exit code `21` if the EAC packages and the Arch packages
   do not fit yet, saying whether Arch or CachyOS is behind, or if a module this machine
   needs, `linux-cachyos-eac-zfs`, `linux-cachyos-eac-r8125` or
   `linux-cachyos-eac-nvidia-580xx`, is missing from `[cachyos]` or does not fit;
   `/var/lib/pacman/sync` stays untouched until the pins fit), the ESP moved
   to `/boot` if needed, the EAC packages in one full-upgrade transaction, the
   CachyOS-signed systemd-boot, the `CachyOS (EAC)` entry (`loader/entries/cachyos-eac.conf`,
   same options as the CachyOS wiki), entries for your normal kernels, a static
   verification, and vendor-specific steps for the firmware visit.
2. **Firmware visit** (you): clear the Secure Boot keys and enable Secure Boot. Some
   firmware (seen on a Lenovo laptop) turns Secure Boot off again when the keys are
   reset; setup reminds you to check it after the second run.
3. **Second run** (type `enroll`). Needs a boot through systemd-boot with the firmware in
   Setup Mode (exit code `6` otherwise, with the firmware steps). `sbctl create-keys`,
   `sbctl enroll-keys --microsoft --custom` (plus `--firmware-builtin` where the firmware
   has default keys and the vendor allows it), `sbctl sign -s` for your normal kernel or
   unified kernel image, then it checks db and the signatures. Without Setup Mode but with
   existing sbctl keys, it only appends the CachyOS EAC CA, as `eac-setup` does.
4. **Third run**, after rebooting into your normal kernel: confirms Secure Boot is
   enforced.

Exit codes of `setup`: `0` done (this run), `4` declined, `5` verification failed, `6`
waiting for you (firmware visit or reboot), `7` consent needed (see below), `20`
unsupported, `21` waiting for CachyOS.

### Kernels that lose the NVIDIA driver

The EAC NVIDIA module conflicts with the NVIDIA DKMS packages (`NVIDIA-MODULE`), so
setup replaces them in the same transaction. A kernel without a precompiled NVIDIA
module then boots without the NVIDIA driver (nouveau):

- Turing and newer (`nvidia-open-dkms`, `nvidia-dkms`, `nvidia-580xx-dkms` or
  `nvidia-580xx-open-dkms`): every kernel except `linux` and `linux-lts`, which get
  `nvidia-open` / `nvidia-open-lts`, for example `linux-zen`.
- Maxwell to Volta (`nvidia-580xx-dkms` or `nvidia-580xx-open-dkms`): every Arch kernel,
  `linux` and `linux-lts` included; no precompiled 580xx module exists for them.

`check` names those kernels in an `[ASK!]` line. Before it changes anything, setup lists
them and asks you to type `accept` (any other answer means no: exit code `4`, nothing
changed). Without a terminal it does not ask: it stops with exit code `7` and changes
nothing, unless you agree in advance:

```sh
sudo bin/eac-arch setup --accept-kernels-without-nvidia
```

`--dry-run` shows that consent would be required. `update` applies the same rule when it
replaces an NVIDIA DKMS package that was installed again after setup (same flag, same exit
codes). `dkms` itself stays installed; if nothing else uses it (`dkms status` lists no
other modules), you can remove it by hand: `sudo pacman -Rns dkms`.

## Play

```sh
bin/eac-arch play               # asks, then reboots once into "CachyOS (EAC)"; -y skips the question
```

The boot after that is your normal kernel again. `play` refuses (exit code `6`) until
setup is complete, Secure Boot is enforced and systemd-boot lists the entry. You can also
pick "CachyOS (EAC)" in the boot menu, or run
`systemctl reboot --boot-loader-entry=cachyos-eac.conf` yourself.

Every change is recorded in `/var/lib/eac-arch/journal`.

## Game fixes

```sh
eac-arch fix list
sudo eac-arch fix apply fortnite-nvidia    # asks first; -y skips the question
sudo eac-arch fix remove fortnite-nvidia
```

Optional, reversible workarounds for known game problems, described in
[docs/known-issues.md](docs/known-issues.md). `fortnite-nvidia` stops Fortnite's D3D12
mode from hanging on NVIDIA GPUs (Xid 109) by disabling one vkd3d-proton extension in your
session environment. The file goes into the home of the user who ran `sudo`, owned by
that user, and takes effect after the next login. The final `setup` run offers it when it
finds an NVIDIA GPU, and `check` says whether it is applied.

## Rollback

```sh
bin/eac-arch --dry-run rollback   # what the next rollback undoes
sudo bin/eac-arch rollback        # undoes the newest phase (type "rollback"); run again for the previous one
```

`rollback` undoes the journal of the newest phase in reverse order: saved files are put
back, new files and directories removed, and the recorded undo command of each step runs
(`bootctl remove`, `pacman -Rns` of the packages setup added, together with the packages
it recorded as installed from `[cachyos]`, the ESP moved back, the CachyOS key deleted).
After moving the ESP back it copies your installed kernels back to the old `/boot` and
runs `mkinitcpio -P`. If it stops half way, the next run continues where it stopped.

The NVIDIA user space you had before setup stays: before its transaction, setup marks the
NVIDIA user-space packages it keeps (for example `nvidia-580xx-utils` when it replaces
`nvidia-580xx-dkms`) as explicitly installed if they were installed as dependencies, so
`pacman -Rns` of the EAC packages does not take them along; rollback restores their install
reason afterwards (if setup's transaction is declined, at once). The NVIDIA packages that setup replaced are not reinstalled (they may
come from the AUR): rollback names them so you can reinstall them.

Two things it cannot undo from Linux, and says so: enrolled Secure Boot keys (use "Restore
factory keys" in the firmware) and the system upgrade done with the EAC packages. Undoing
phase 1 needs Secure Boot off and your normal kernel running (exit code `6` otherwise).

## Why

EAC Linux v2 only accepts a boot that it can trust end to end:

- UEFI **Secure Boot** enforced, with a kernel signed by a trusted CA
- **TPM 2.0** with measured boot
- `lockdown=integrity`, **signed modules only** (`module.sig_enforce=1`)
- **IOMMU** on, **kexec** off, the **BPF LSM** enabled

CachyOS ships all of this: `linux-cachyos-eac`, `systemd-boot-cachyos-signed` (both signed
by the *CachyOS EAC CA*) and the `eac-setup` / `eac-status` scripts. Those scripts assume a
CachyOS install. Getting the same result on Arch by hand is possible but full of traps:
the ESP must sit at `/boot`, `[cachyos]` in `pacman.conf` silently stops your AUR packages
from updating, the NVIDIA DKMS module conflicts with the EAC NVIDIA module, some firmware
only leaves Setup Mode after a reset, and clearing keys also wipes `dbx`.

`eac-arch` automates that migration, built from a real one done by hand, step by step.

## Goals

In priority order:

1. **Never leave a machine unbootable.** Detect first, refuse unsupported layouts with a
   clear reason, back up everything, keep a rescue path, provide rollback.
2. **One pass for the user.** All questions up front, then it runs.
   Target: **3 reboots and 1 visit to the firmware setup.**
3. **Minimal footprint on Arch.** No switch to CachyOS `v3`/`v4` repositories, no
   `cachyos-settings` (it changes sysctl, udev, zram, journald and more), only the EAC
   packages. Your AUR packages keep updating.

## How it works

| Step | What happens | Reboot |
|---|---|---|
| `eac-arch check` | Read-only report and verdict: *ready*, *ready with changes* (listed), or *unsupported* (why). | – |
| `eac-arch setup`, phase 1 | Asks every question, then: backups, `[cachyos]` via a separate pacman config, EAC packages, boot loader, EAC boot entry, static verification. Stops before any risky step if a check fails. | → firmware |
| Firmware (you) | Vendor-specific instructions: clear the Secure Boot keys (Setup Mode) **and** enable Secure Boot in the same visit (check it again after phase 2 if your firmware turned it off). | → Linux |
| Phase 2 (`setup` again) | Confirms the new boot loader is running, enrolls keys (yours + Microsoft + CachyOS EAC CA), signs your normal kernel/UKI, verifies. | 2 |
| Normal boot check (`setup` again) | Secure Boot enforced, your usual kernel boots. Offers the EAC boot. | 3 |
| `eac-arch play` | Reboots once into the EAC entry. | on demand |

Afterwards:

- `sudo eac-arch update` updates Arch **and** the EAC packages in a single pacman
  transaction. The EAC packages pin exact `nvidia-utils` (`nvidia-580xx-utils` for the
  580xx module) and `systemd` versions; if Arch is ahead of CachyOS, it tells you to
  **wait** (exit code `21`) and changes nothing; the same happens when ZFS or r8125 is in
  use, or the GPU needs the 580xx module, and `[cachyos]` lacks the signed module. The pins
  are checked against databases synced into a private path
  (`/var/lib/eac-arch/checkdb`, like `checkupdates`), so a refused update never leaves
  `/var/lib/pacman/sync` half updated. It never forces. A new signed systemd-boot is
  copied to the ESP afterwards. An `IgnorePkg` block written by an older eac-arch is
  brought up to date. If an NVIDIA DKMS package was installed again after setup
  (`nvidia-open-dkms` on Turing and newer, `nvidia-580xx-dkms` or `nvidia-580xx-open-dkms`
  on any NVIDIA GPU), update brings the EAC NVIDIA module back and replaces it in the same
  transaction, with the same plan as setup (precompiled `nvidia-open` / `nvidia-open-lts`,
  the 580xx user space swapped on Turing), after the same consent
  (`--accept-kernels-without-nvidia`, exit codes `4` and `7`). An NVIDIA driver that setup
  would refuse (see [Known limitations](#known-limitations-expected)) makes update stop
  with exit code `20` before changing anything. Packages that setup installed from
  `[cachyos]` besides the EAC packages (see below) are upgraded from `[cachyos]` in the
  same transaction, so their version pins keep matching.
- `eac-arch status` (no root needed) shows the setup phase, the next step and the Secure
  Boot state; `--porcelain` for scripts.
- `eac-arch rollback` undoes the migration phase by phase (implemented, see [Rollback](#rollback)).

Your normal kernel stays your default boot entry. The EAC kernel is booted on demand, for
one boot, when you want to play.

## What it changes on your system

- Adds the CachyOS packaging key to the pacman keyring (locally signed) and `[cachyos]`
  **only to a separate pacman config**, `/etc/eac-arch/pacman.conf`, used by setup and
  `eac-arch update`. `/etc/pacman.conf` gets an `IgnorePkg` block for the EAC packages
  (`linux-cachyos-eac`, its NVIDIA, ZFS and r8125 modules, `systemd-boot-cachyos-signed`,
  `cachyos-eac-signing-key`; they also exist, unsigned, in the AUR) and nothing else, so
  plain `pacman -Syu` and AUR helpers keep working as before and leave the EAC packages
  alone.
- When the EAC packages need packages that only `[cachyos]` has (on Maxwell to Volta
  without `nvidia-580xx-utils`: `nvidia-580xx-utils`, `opencl-nvidia-580xx` and their
  `lib32-` packages, all from `[cachyos]`), setup and update record them in
  `/var/lib/eac-arch/cachyos-packages` (root only). Recorded packages are upgraded from
  `[cachyos]` by `eac-arch update` (not ignored like your AUR packages), are added to the
  `IgnorePkg` block of `/etc/pacman.conf` (so AUR helpers leave them alone too), and are
  removed by rollback (except those other installed packages still need; rollback names
  them). On a machine set up by an older eac-arch, update infers the record only for
  packages the installed EAC packages depend on in `[cachyos]`, installed with a verified
  signature, built by the `[cachyos]` packager and at the `[cachyos]` version; for others
  it explains how to record them. A package built from the AUR is never taken for a
  `[cachyos]` one, also when it was recorded before and rebuilt from the AUR since.
- Installs `linux-cachyos-eac`, `systemd-boot-cachyos-signed`, `cachyos-eac-signing-key`,
  and the matching EAC NVIDIA module if you have an NVIDIA GPU, plus `sbctl`,
  `sbsigntools` and `tpm2-tools` from Arch.
- Replaces your boot loader with the CachyOS-signed systemd-boot (ESP mounted at `/boot`;
  an ESP at `/efi` or `/boot/efi` is moved there, its `fstab` entry changed). Adds the
  `CachyOS (EAC)` entry and, if needed, entries for your normal kernels; your normal kernel
  stays the default in `loader.conf`.
- Enrolls your own Secure Boot keys, Microsoft's (required for GPU option ROMs) and the
  CachyOS EAC CA.

It never signs the EAC kernel or the CachyOS boot loader with your own keys, never installs
`linux-cachyos-eac-headers`, and never puts a disk-encryption keyfile on the ESP.

## Known limitations (expected)

- **DKMS modules do not load in the EAC boot** (signed modules only, no EAC headers).
  VirtualBox, out-of-tree Wi-Fi drivers and similar will be unavailable there.
  Your normal boot is unaffected.
- **ZFS** is detected whether it comes from `zfs-dkms` or a prebuilt module (`zfs-linux`,
  `zfs-linux-lts`, ...): any installed `zfs*` package, the loaded `zfs` module, an imported
  pool or a ZFS root file system. setup then always installs the signed
  `linux-cachyos-eac-zfs` with the EAC kernel, and stops before installing anything if
  `[cachyos]` does not provide it (or it pins another `zfs-utils` than the installed one).
  ZFSBootMenu, or running with the ESP unmounted, is reported by `check` but refused by setup.
- **r8125** (the out-of-tree Realtek RTL8125 driver) is detected from an installed r8125
  package (`r8125`, `r8125-dkms`, `linux-*-r8125`), its DKMS tree or the loaded `r8125`
  module. setup and update then always install the signed `linux-cachyos-eac-r8125`, and
  stop before installing anything if `[cachyos]` does not provide it: without it the EAC
  boot may have no wired network. An RTL8125 driven by the in-kernel `r8169` needs nothing.
- **NVIDIA**: `nvidia-open-dkms` has to be replaced by a precompiled module
  (`nvidia-open` / `nvidia-open-lts`). On Turing and newer, `nvidia-580xx-dkms` and
  `nvidia-580xx-open-dkms` are replaced the same way, together with the installed 580xx
  user-space packages (`nvidia-580xx-utils` → `nvidia-utils`, and the `lib32-`, OpenCL
  and settings packages), because `linux-cachyos-eac-nvidia-open` needs the current
  `nvidia-utils`. **This Turing + 580xx path (driver 580 → 620, including the `lib32-`,
  OpenCL and settings packages) is untested on real hardware.** Pre-Turing cards (Maxwell
  to Volta) need `linux-cachyos-eac-nvidia-580xx`, which is untested on real hardware. `check` reports a
  blocker if `[cachyos]` does not provide it, or if its `nvidia-580xx-utils` pin does not
  match the installed `nvidia-580xx-utils` (from the AUR); setup and update check both
  again against fresh databases and stop before installing anything (exit code `21`).
  `nvidia-580xx-dkms` and `nvidia-580xx-open-dkms` conflict with the EAC 580xx module
  (`NVIDIA-MODULE`), so setup replaces them in the same transaction (pacman asks; answer
  y), and update does the same if one was installed again later; `nvidia-580xx-utils`
  stays. A Maxwell to Volta GPU still on the **current** NVIDIA branch (`nvidia-utils`,
  `nvidia-dkms`, `nvidia-open`, ...) is refused: `check` reports a blocker and setup and
  update stop before changing anything (exit code `20`). The 580xx module needs
  `nvidia-580xx-utils`, which conflicts with `nvidia-utils`, and the current branch no
  longer supports these GPUs; switch to the 580xx branch first (for example
  `nvidia-580xx-dkms` and `nvidia-580xx-utils` from the AUR), reboot, and run `check`
  again. The 580xx paths that install 32-bit packages need `[multilib]`: the Turing swap
  of `lib32-nvidia-580xx-utils` / `lib32-opencl-nvidia-580xx`, and `nvidia-580xx-utils`
  from `[cachyos]` (it depends on its `lib32-` packages). With `[multilib]` disabled,
  `check` reports a blocker and setup and update stop before installing anything. Neither Arch nor `[cachyos]` has a precompiled 580xx module for `linux`,
  `linux-lts` and the other Arch kernels, so **your normal kernels boot without the NVIDIA
  driver afterwards** (nouveau). setup and update need your consent for that, see
  [Kernels that lose the NVIDIA driver](#kernels-that-lose-the-nvidia-driver).
- Only systemd-boot is used for the EAC boot, with the ESP mounted at `/boot`. A separate
  `/boot` partition, XBOOTLDR, shim/MOK, dracut and non-x86_64 systems are refused.

## Tested

| Path | Real hardware | Synthetic tests |
|---|---|---|
| Laptop, AMD CPU, AMD + NVIDIA hybrid graphics (`nvidia-open-dkms` → `nvidia-open-lts`) | yes, one machine | yes |
| Unified kernel image started by the firmware, ESP moved from `/boot/efi` to `/boot` | yes | yes |
| LUKS root without TPM unlocking | yes | yes |
| Lenovo firmware steps | yes | – |
| `check`, setup phases 1 and 2, final check, `play`, NVIDIA driver in the EAC boot | yes | yes |
| Fortnite with Easy Anti-Cheat in the EAC boot | yes | – |
| `fix fortnite-nvidia` | the workaround itself, set by hand on another NVIDIA machine | yes |
| GRUB, an existing systemd-boot, Intel CPUs, ASUS / Gigabyte / MSI firmware steps | no | yes |
| `rollback`, `update` | no | yes |
| NVIDIA 580xx DKMS replaced (`nvidia-580xx-dkms`, `nvidia-580xx-open-dkms`; Maxwell to Volta and Turing), consent for kernels that lose the NVIDIA driver | no | yes |
| ZFS (DKMS or prebuilt, ZFS root) and `linux-cachyos-eac-zfs` | no | yes |
| r8125 (out-of-tree Realtek RTL8125 driver) and `linux-cachyos-eac-r8125` | no | yes |
| Maxwell to Volta with `linux-cachyos-eac-nvidia-580xx` | no | yes |
| Turing or newer on 580xx: driver 580 → 620 swap incl. `lib32-`, OpenCL and settings packages | no | yes |
| Packages installed from `[cachyos]` (record, upgrade by update, removal by rollback, inference for older setups) | no | yes |
| update replacing a reinstalled `nvidia-open-dkms` on Turing and newer | no | yes |
| Rollback keeping the NVIDIA user space from before setup (`pacman -D`) | no | yes |
| Refusals: Maxwell to Volta on the current NVIDIA branch, 580xx paths with `[multilib]` disabled | no | yes |

ZFS, r8125 and all NVIDIA 580xx handling, the record of packages installed from
`[cachyos]` and the rollback of the NVIDIA user space were only tested on simulated
machines (the synthetic tests), never on real hardware.

Reports from other machines, working or not, are welcome: open an issue with the output of
`eac-arch check`, and say how far you got (setup phase, game). Read the output before
posting: it shows your board model (remove that line if you prefer) and can show device
paths from your kernel command line.

## Requirements

UEFI firmware with Secure Boot and TPM 2.0, an up-to-date Arch Linux, enough free space on
the ESP for a second kernel and initramfs, a USB stick with the Arch ISO for rescue, and
a backup.

## CachyOS packages

`eac-arch` neither includes nor runs CachyOS code. It installs CachyOS's signed packages
from `[cachyos]` with pacman, which verifies them against the CachyOS packaging key
(`882D CFE4 8E20 51D4 8E25 62AB F3B6 0748 8DB3 5A47`). The boot entry follows the
[CachyOS wiki](https://wiki.cachyos.org/configuration/easy_anti_cheat/) and CachyOS's
`eac-setup` (from <https://github.com/CachyOS/CachyOS-Settings>), which `eac-arch` does not
use. To double-check an EAC boot, CachyOS's own `eac-status` script can be run by hand.

## Development

```sh
make test        # lint (bash -n, shellcheck if installed), smoke, unit, scenario and setup tests
tests/check.sh fresh-grub-nvidia     # one scenario, with the human-readable report
tests/check.sh --update              # rewrite expected outputs after an intended change
```

Scenario tests (`tests/scenarios/*.sh`) build synthetic machines at test time: system
files go into a fake root (`EAC_ARCH_SYSROOT`), command output into a fixture directory
(`EAC_ARCH_FIXTURES`), and the porcelain output must match the `.expected` file.

Setup tests (`tests/setup.sh`, `make test-setup`) run setup, rollback, update, status and
play on the same synthetic machines. Files are
written into the fake root; commands that change the system (pacman, bootctl, mount) are
only appended to a command log (`EAC_ARCH_CMD_LOG`) and never run. With a fake root and no
command log, setup refuses to run any command. All changes go through `lib/actions.sh`,
which implements `--dry-run`, the backups and the journal.

All detection code reads system files through `EAC_ARCH_SYSROOT` and command output
through `EAC_ARCH_FIXTURES`, so the test suite runs without root against synthetic
fixtures. Fixtures must never contain real identifiers (UUIDs, hostnames, keys, MAC or IP
addresses, package lists); use obvious placeholders. CI (`.github/workflows/test.yml`)
runs `make test` in an Arch Linux container.

## Disclaimer

This project changes your boot chain and your Secure Boot keys. A mistake there can leave
a machine that does not boot until you fix it from a live USB or reset the firmware.
It comes with **no warranty** (see the license). Have a backup and a rescue USB.

**Not affiliated** with, endorsed by or supported by Epic Games, Easy Anti-Cheat or
CachyOS. "Easy Anti-Cheat" is a trademark of its owner. Please do not report problems with
this tool to CachyOS or Epic.

## License

[GPL-3.0-or-later](LICENSE).
