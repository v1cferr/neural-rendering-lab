# Candidates: what exists, what it really does, what can run here

Investigated on 2026-11-28. "Verified" means checked on this machine or in the source code.
"Reported" means a claim from a project's README or issues that the lab has not reproduced.

## First, what kind of technique is each one?

These four get conflated, and only the last one is what DLSS 5 Neural Rendering is about.

| Category                                  | What it does                                                                             | Examples                                      | Changes lighting/materials?            |
| ----------------------------------------- | ---------------------------------------------------------------------------------------- | --------------------------------------------- | -------------------------------------- |
| Upscaling (temporal SR)                   | Renders fewer pixels, reconstructs the output resolution from motion vectors and history | XeSS SR, FSR 2/3/4, DLSS SR, WoW's own FSR 1  | No: it reconstructs what the game drew |
| Frame generation                          | Interpolates extra frames between rendered ones                                          | XeSS FG, FSR FG, DLSS FG, OptiScaler's OptiFG | No: more frames, same content          |
| Conventional post-processing              | Fixed shader math on the final image                                                     | CAS, SMAA, LUTs, ReShade FX via vkBasalt      | Only as a global filter                |
| Neural rendering / neural post-processing | A trained network redraws the frame's appearance                                         | DLSS 5 NR, image-restoration CNNs             | Yes, by inference from the image       |

DLSS 5 NR, as the community reimplementations run it, is a **neural pass on the final colour
image**. Upstream's notes call it a one-step pixel-space diffusion model: a 71-block U-Net with
Swin stages and a ViT bottleneck, 145.8 M parameters (reported). On Linux it receives the
presented frame at `vkQueuePresentKHR`, with no G-buffer, depth or material IDs. So its
"better lighting and materials" come from a learned prior over colour images. They are not a
re-render of the scene. A sharpening shader is not comparable to it, and neither is an
upscaler.

## The projects

| Project                                                                                   | Category                                             | Linux path                                                                                               | Weights                                                                                                                            | License                                                 | Verdict for this lab                                                                                                                                             |
| ----------------------------------------------------------------------------------------- | ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Uzbekunknown/dlss-nr-on-intel](https://github.com/Uzbekunknown/dlss-nr-on-intel)         | Neural rendering (DLSS 5 NR reimplementation)        | **Yes**: built from source; a Vulkan layer hands presented frames to a daemon running the network on XMX | **Not shipped**. Extracted by the user from NVIDIA's `nvngx_dlssnr.dll` (RCDATA `WEIGHTS_HT`, `WEIGHTS_CC_SMALL_FP8`) via MLX-DLSS | Apache-2.0 (code)                                       | **Prime candidate.** The engine runs here (verified). The weights are the blocker ([legal.md](legal.md))                                                         |
| [geladons/DLSS5_INTEL](https://github.com/geladons/DLSS5_INTEL)                           | Neural rendering, a fork of the above                | No: Windows only (`nr_layer_win.c`, `.cmd` builds)                                                       | User-supplied, NVIDIA-derived                                                                                                      | Apache-2.0 (formerly MIT)                               | Excluded: Windows-only, dormant since 2026-10-13, about 210 ms/frame at 960x576 on an Arc Pro B50 (reported)                                                     |
| [gggz114514-oss/intel-dlss5nr-dx12](https://github.com/gggz114514-oss/intel-dlss5nr-dx12) | Neural rendering via an OptiScaler-derived DX12 host | No: Windows, MSVC                                                                                        | **The release redistributes extracted NVIDIA weights** (`*_weights.fp16.bin` in the installer manifest)                            | MIT / GPL-3.0 parts                                     | **Excluded**: redistributes proprietary weights, and installs by patching game folders                                                                           |
| [DadSchoorse/vkBasalt](https://github.com/DadSchoorse/vkBasalt)                           | Conventional post-processing layer                   | Yes, native Vulkan layer; works under VKD3D-Proton                                                       | None                                                                                                                               | Zlib                                                    | Not neural. Unmaintained since 2023. A reference design for a swapchain layer                                                                                    |
| [optiscaler/OptiScaler](https://github.com/optiscaler/OptiScaler)                         | Upscaler swapping + frame generation                 | Under Proton/Wine (has `setup_linux.sh`)                                                                 | Uses vendor binaries                                                                                                               | GPL-3.0                                                 | Not neural rendering. It needs a game exposing DLSS/FSR2+/XeSS inputs; WoW's upscaler options still need checking in-game                                        |
| [intel/xess](https://github.com/intel/xess)                                               | Neural upscaling + FG + XeLL                         | **No Linux `.so`**: Windows DLLs only, with Vulkan entry points inside them                              | Embedded in the binary                                                                                                             | Intel Simplified Software License (binary); headers MIT | Upscaler, not NR. A closed binary, against the FOSS preference                                                                                                   |
| [reshade/reshade](https://github.com/reshade/reshade)                                     | Conventional post-processing injector                | Windows, via Wine; vkBasalt reuses its FX language                                                       | None                                                                                                                               | BSD-3                                                   | Not neural                                                                                                                                                       |
| [flightlessmango/MangoHud](https://github.com/flightlessmango/MangoHud)                   | Telemetry overlay                                    | Yes, already active in the bottle                                                                        | None                                                                                                                               | MIT                                                     | **Used** for baseline frametime logging                                                                                                                          |
| [daniel-schuermann/mesa](https://github.com/daniel-schuermann/mesa)                       | Mesa fork                                            | n/a                                                                                                      | n/a                                                                                                                                | MIT                                                     | **Not relevant**: a 2020 mirror with early ACO (AMD compiler) branches. Nothing for ANV or cooperative matrix. ANV's cooperative-matrix work is in upstream Mesa |
| [Tencent/ncnn](https://github.com/Tencent/ncnn)                                           | General Vulkan inference engine                      | Yes                                                                                                      | Any model you bring                                                                                                                | BSD-3                                                   | **FOSS fallback engine**: has `VK_KHR_cooperative_matrix` kernels (reported, e.g. `gemm_int8_cm.comp`)                                                           |
| Real-ESRGAN / Real-CUGAN / waifu2x (`*-ncnn-vulkan`)                                      | Neural super-resolution/restoration                  | Yes, offline CLIs                                                                                        | Freely licensed (Real-ESRGAN models BSD-3)                                                                                         | MIT                                                     | A legal neural baseline for screenshots. Restoration, not relighting. Pinned to old ncnn, so probably no cooperative matrix                                      |
| [bloc97/Anime4K](https://github.com/bloc97/Anime4K)                                       | Small CNNs as GLSL shaders                           | Yes (mpv)                                                                                                | MIT                                                                                                                                | MIT                                                     | Real-time, but trained on anime. Not a game-appearance model                                                                                                     |

The audit of the non-primary repositories was delegated and spot-checked. The primary
candidate was cloned and read directly.

## Why `dlss-nr-on-intel` is the most likely to work on the B580

- Its kernels are written for Xe2's 8x16x16 fp16 x fp16 -> fp32 shape, which this driver
  offers (config 1 in [environment.md](environment.md)). Verified: its probe reports
  "NR's kernels run here".
- It runs on Mesa ANV on Linux, which is upstream's own main development platform (Arch +
  Mesa on an Arc 140V).
- D3D12 games reach it through VKD3D-Proton on Linux, which is exactly WoW's path here.
- Players report the B580 as the fastest Arc measured.
- It is the only Linux-capable implementation in the list.

Measured here with **random weights**, so the cost is real and the picture is noise:
[network-cost.md](network-cost.md).

## Decision

1. **Engine**: dlss-nr-on-intel's XMX runtime, pinned in `nix/dlss-nr-runtime.nix`. Done and
   benchmarked weight-free.
2. **Weights**: blocked on an authorization decision that belongs to the owner, not to the
   lab ([legal.md](legal.md)). Nothing in this repository extracts them.
3. **Legal neural baseline for screenshots**: an ncnn-based restoration model with a free
   licence. It produces real images now, labelled as restoration, not as "DLSS 5".
4. **Live path into WoW**: outside the game process, at the compositor or capture level
   ([legal.md](legal.md#integration-options-for-wow)). Only after the static phase proves the
   look is worth the cost.
