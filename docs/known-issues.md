# Known issues

Problems seen with games after a working EAC setup, and what eac-arch does about them.

## Fortnite freezes on NVIDIA (Xid 109, "Application Hang Detected")

**Affects:** NVIDIA GPUs, Fortnite in *Performance* mode. That mode is D3D12
(`D3D12_ES31`), so it runs through vkd3d-proton, not DXVK.

**Symptoms:** after a while the game freezes with Unreal Engine's "Application Hang
Detected", or falls into the Crash Reporter.

- `dmesg` (or `journalctl -k`) shows:
  `NVRM: Xid (PCI:...): 109, pid=..., name=GameThread, ... CTX SWITCH TIMEOUT`
- `FortniteGame.log` shows `DXGI_ERROR_DEVICE_REMOVED`.

**Cause:** vkd3d-proton uses the Vulkan extension `VK_NV_raw_access_chains`, which ends
in a GPU context switch timeout on NVIDIA. A frame rate limit only delays the hang.

**Fix:** tell vkd3d-proton not to use that extension, for the whole user session, so it
applies no matter how the launcher is started:

```sh
sudo eac-arch fix apply fortnite-nvidia    # asks first; -y skips the question
```

This writes `~/.config/environment.d/eac-arch-vkd3d.conf` for the user who ran `sudo`
(owned by that user, never in root's home) with:

```
VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains
```

It takes effect after you **log out and back in**. `sudo eac-arch setup` offers the same
step at the end when it finds an NVIDIA GPU, and `eac-arch check` reports whether it is
applied.

**Check:** after logging in again,

```sh
systemctl --user show-environment | grep VKD3D
eac-arch fix list
```

**Undo:**

```sh
sudo eac-arch fix remove fortnite-nvidia
```

then log out and back in. `eac-arch rollback` of phase 2 removes it too.

If `VKD3D_DISABLE_EXTENSIONS` is already set in one of your `environment.d` files, eac-arch
leaves it alone and tells you to add `VK_NV_raw_access_chains` to it yourself.

Other games that use vkd3d-proton are not affected by disabling the extension. This is a
**workaround** until vkd3d-proton or the NVIDIA driver fixes the hang; remove it when a
fixed version is out.
