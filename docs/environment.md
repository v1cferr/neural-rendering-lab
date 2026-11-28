# Environment

Measured on the machine on 2026-11-28 with `nix run .#diagnose`. The raw snapshot is
[`results/environment/diagnose-20261128T140218Z.json`](../results/environment/diagnose-20261128T140218Z.json).
Re-run the command after any driver, kernel, Wine or Bottles change and diff the JSON.

## Hardware

| Component     | Value                                                                     | How it was verified                        |
| ------------- | ------------------------------------------------------------------------- | ------------------------------------------ |
| GPU           | Intel Arc B580 (BMG G21), PCI `8086:e20b`, subsystem `1849:6020` (ASRock) | sysfs, vulkaninfo                          |
| Kernel driver | `xe`                                                                      | `/sys/class/drm/card0/device/driver`       |
| PCIe link     | 16 GT/s (Gen4) x8, the card's maximum                                     | upstream port of the GPU's internal switch |
| Resizable BAR | Enabled: BAR2 is 16 GiB, covering all VRAM                                | `/sys/bus/pci/devices/…/resource`          |
| VRAM          | 11.93 GiB device-local heap                                               | `VkPhysicalDeviceMemoryProperties`         |
| Power limit   | 210 W cap (420 W critical)                                                | xe hwmon `power1_cap`                      |
| GPU clock     | 400-2850 MHz (RPn-RP0), 1200 MHz idle                                     | xe `tile0/gt0/freq0`                       |
| CPU           | Intel Core i5-11400, 6C/12T, AVX-512                                      | `/proc/cpuinfo`                            |
| RAM           | 15.4 GiB, plus 23 GiB swap (11 GiB of it in use when probed)              | `/proc/meminfo`                            |
| Displays      | DP-1 2560x1440 at 180 Hz, VRR on (main); DP-2 1920x1080 at 144 Hz         | `hyprctl monitors -j`                      |

The PCIe endpoint of the GPU itself always reads 2.5 GT/s x1. That is Battlemage's internal
switch, not the real link, so the script walks up to the first upstream port wider than x1.

## Software

| Layer           | Version                                                                       |
| --------------- | ----------------------------------------------------------------------------- |
| NixOS           | 26.05.20261122.0dc498b (Yarara), nixpkgs `0dc498bf`                           |
| Kernel          | 7.3.5                                                                         |
| Mesa (ANV)      | 26.1.8, Vulkan 1.4.354, conformance 1.4.0.0                                   |
| Vulkan loader   | 1.4.341 (inside the lab's dev shell)                                          |
| Session         | Wayland, Hyprland v0.57.2                                                     |
| Bottles         | 67.7, the nixpkgs package (bubblewrap FHS), not Flatpak                       |
| Wine runner     | `wine-staging-11`, which WoW reports as Wine 11.12.0                          |
| DXVK            | `dxvk-3.1.1`, enabled in the bottle                                           |
| VKD3D-Proton    | `vkd3d-proton-3.0.1-3-074c5b6`, enabled in the bottle                         |
| Bottle settings | `Battlenet`: win10, ntsync, MangoHud on, vkBasalt off, FSR off, gamescope off |

The NixOS module for the GPU lives in the dotfiles (`modules/nixos/hardware/intel-arc-b580.nix`):
`xe` loaded in the initrd, Mesa from the stable channel, and `intel-compute-runtime` for
OpenCL/Level Zero. MangoHud is configured there to log every frame into
`~/.local/state/mangohud`, toggled with `Shift_L+F2`. The baseline reuses that log.

## Cooperative matrix (XMX)

`vulkaninfo` only says that `VK_KHR_cooperative_matrix` exists. The lab's `coopmat-list`
(`nix build .#coopmat-list`) lists the shapes the driver accelerates:

| M   | N   | K   | A, B  | Accumulator / result | Scope    |
| --- | --- | --- | ----- | -------------------- | -------- |
| 8   | 16  | 16  | fp16  | fp16                 | subgroup |
| 8   | 16  | 16  | fp16  | fp32                 | subgroup |
| 8   | 16  | 16  | bf16  | bf16                 | subgroup |
| 8   | 16  | 16  | bf16  | fp32                 | subgroup |
| 8   | 16  | 32  | sint8 | sint32               | subgroup |
| 8   | 16  | 32  | uint8 | uint32               | subgroup |

- The hardware has **no FP8** in the matrix units. FP8 weights must be decoded to fp16 first.
- `VK_NV_cooperative_matrix2` is advertised, but it reports **no** flexible-dimension configs.
- Cooperative matrix works in the **compute stage only**, so any neural pass is a compute
  dispatch.
- `cooperativeMatrixRobustBufferAccess = false`, so kernels must pad their edges themselves.
- Subgroups are 16 or 32 lanes, with 48 KiB of shared memory per workgroup.

Microbenchmark from the upstream probe: 8x16x16 fp16 computes exact results at
**72-74 TFLOP/s**, against 10-11 TFLOP/s for vector FP32 FMA. The XMX path is real and about
7x the vector units.

Other extensions that matter later: `VK_KHR_shader_bfloat16`, `VK_KHR_shader_integer_dot_product`
(4x8-bit packed is accelerated), `VK_KHR_external_memory_fd` and `VK_EXT_external_memory_dma_buf`
with `VK_EXT_image_drm_format_modifier` (needed for zero-copy frame import), `VK_KHR_present_wait`,
`VK_EXT_mesh_shader`, `VK_KHR_ray_query` and `VK_KHR_acceleration_structure`.

## World of Warcraft: Forever

| Item               | Value                                                                                                   |
| ------------------ | ------------------------------------------------------------------------------------------------------- |
| Install            | `/mnt/windows/Games/World of Warcraft/_forever_` (NTFS disk), symlinked into the bottle by Home Manager |
| Client             | `World of Warcraft Retail x86_64 1.60.1.71139`                                                          |
| **API in use**     | **Direct3D 12** (`Dx12 Device Create Successful` in `Logs/gx.log`)                                      |
| Shader model       | SM6, mesh shaders on, VRS tier 2, **ray tracing: none**                                                 |
| Disabled by client | `HIGH_MEM_FEATURES` (VRAM budget reported at about 7 GiB)                                               |
| Low latency        | `GxLowLatencyMode: None`                                                                                |
| Window             | 2518x1380 windowed, vsync on (`Config.wtf`)                                                             |
| Quality            | `graphicsQuality 2`, shadows 0, SSAO 0, no FSR/CAS AA mode                                              |

So the real pipeline is:

```text
WoW Forever (D3D12, SM6)
    -> VKD3D-Proton 3.0.1 (D3D12 -> Vulkan)     [DXVK is enabled in the bottle but unused by WoW]
    -> Vulkan loader (+ MangoHud implicit layer)
    -> Mesa ANV 26.1.8
    -> xe kernel driver (Linux 7.3.5)
    -> Arc B580 (Xe2, 20 Xe-cores, XMX)
```

### How the game is launched

WoW runs in the `Battlenet` bottle (the directory; Bottles shows the name `Battle.net`).
Its programs, launcher entries and links are declared in the dotfiles
(`modules/home/apps/bottles.nix`, `docs/notes/apps/bottles.md`):

```text
bottles-world-of-warcraft.desktop
    -> bottles-launch world-of-warcraft            (a store path, not on $PATH)
    -> bottles-cli run -b Battle.net -p "World of Warcraft"
    -> World of Warcraft Launcher.exe --productcode=wowf   (program entry: vkd3d true)
    -> Battle.net -> _forever_/Wow.exe
```

The bottle has no `Limit_System_Environment`, so Bottles copies the caller's whole
environment into Wine (`WineEnv(os.environ.copy())` in Bottles 67.7), and its own `env.add`
never overrides a variable that is already set. **Variables such as `MANGOHUD_CONFIG` or
`VKD3D_*`, set on the command line, therefore reach the game for that session only, with no
edit to `bottle.yml`.** The one catch: if Battle.net is already running, `Wow.exe` is spawned
by it and inherits *its* environment, so the launcher must start from a closed Battle.net.

The MangoHud config (version 0.8.3) comes from the dotfiles. It logs every frame
(`log_interval=0`) into `~/.local/state/mangohud`, toggled with `Shift_L+F2`. That folder
held no logs when probed.

Two observations for later phases:

1. ANV exposes `VK_KHR_ray_query` and `VK_KHR_acceleration_structure`, yet WoW reports
   `rt:None`, so VKD3D-Proton is not exposing DXR on this stack. Whether that is a VKD3D-Proton
   requirement ANV misses, or a config default, is open.
2. WoW reports a 5.4-7.2 GiB memory budget on a 12 GiB card and disables `HIGH_MEM_FEATURES`.
   Any neural pass that runs alongside the game competes for the same budget.

## Constraints that shaped the lab

- About 4-5 GiB of RAM is free with the desktop running, and 11 GiB of swap is already in
  use. Builds run with `-j2`, and memory-heavy work must not run while the game is open.
- The lab never ships its own Vulkan driver. The dev shell and the packages use the host's
  ICDs from `/run/opengl-driver`, and nixpkgs is locked to the host's exact revision so the
  userspace ABI matches.
