# Legal and risk boundaries

This page states what the lab does and does not do, and why. It is an engineering risk
assessment, not legal advice. The lab is meant to be public, so anything it commits has to be
safe to publish.

## Neural network weights

### DLSS 5 NR weights

- The only implementation that runs on Linux (`dlss-nr-on-intel`) ships **no weights**. Its
  `scripts/get_weights.py` drives MLX-DLSS's extractor against a user-supplied
  `nvngx_dlssnr.dll`. It reads the `WEIGHTS_HT` (network A) and `WEIGHTS_CC_SMALL_FP8`
  (network B) RCDATA resources and repacks them into `dlssnr-logical.safetensors`.
- Upstream itself calls the DLL and anything taken from it NVIDIA's, and forbids committing
  it. One fork calls the weights "NVIDIA proprietary data".
- The lab knows of no licence that grants use of these weights outside NVIDIA's own runtime and
  hardware. The DLL reaches end users through games' redistribution, not under an open licence.
- The project brief says: *"before using neural weights, confirm that obtaining and using them
  is authorized; do not extract proprietary weights without authorization."*

**Decision (owner, 2026-11-28): not used.** The owner accepted the recommendation: no
NVIDIA-derived weights. Screenshots go through freely licensed models instead, labelled as
what they are. The lab therefore:

- does not include, download, extract or automate extraction of these weights;
- measures the network's *cost* with random weights of the same shapes. The shape table
  (`weight_spec.json`, Apache-2.0, MLX-DLSS) holds names, shapes and dtypes only; this was
  verified by reading it;
- keeps `.gitignore` rules for `*.safetensors`, `*.bin`, `nvngx_*.dll` and `models/`, so a
  local copy can never be committed by accident.

Should the owner revisit this, they would need to supply a DLL from a
game they own (Hogwarts Legacy with its DLSS 5 update, or NBA 2K27; version 310.9.16 or later
contains both networks) and run upstream's documented script themselves. The lab would then
consume `dlssnr-logical.safetensors` from a path outside the repository, and must still never
commit or publish the weights or images derived from them in a way that redistributes them.

### Other projects

- `gggz114514-oss/intel-dlss5nr-dx12` **redistributes** extracted weights in its release.
  The lab does not use it, and downloads nothing from it.
- Freely licensed alternatives exist for screenshot experiments (e.g. Real-ESRGAN models,
  BSD-3). Each model's licence is recorded beside it in `models/README.md` before use.

## Integration options for WoW

WoW Forever is an online client with anti-cheat. The brief forbids injecting code into it,
altering its memory, modifying its executables or bypassing anti-cheat. Before anything
touches the live game, the lab ranks integration paths by how far they reach into the game:

| Class                              | Mechanism                                                                                                                  | Code inside the WoW process?                                                      | Modifies game files? | Lab stance                                                                                          |
| ---------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------- | -------------------- | --------------------------------------------------------------------------------------------------- |
| A. External capture                | Capture the window (PipeWire / Wayland screencopy), process it in a separate process, show the result in a separate window | No                                                                                | No                   | **Allowed.** The safest; it costs copies and latency                                                |
| B. Compositor-side                 | A nested compositor (e.g. gamescope) that owns the game's buffers via dmabuf and runs the pass before scanout              | No                                                                                | No                   | **Preferred live path** if it works: zero-copy, out of process                                      |
| C. Vulkan layer below VKD3D-Proton | A loader layer at `vkQueuePresentKHR` (how upstream, vkBasalt and the already-active MangoHud work)                        | Yes: a library mapped into the process, but it does not touch game code or memory | No                   | **Gray area.** Only with the owner's explicit authorization, and first on offline demo applications |
| D. D3D12 proxy / hook              | Replacing DLLs in the game folder, or hooking the D3D12 command list (upstream's Windows XeSS/FSR path)                    | Yes                                                                               | Yes                  | **Excluded**                                                                                        |

Notes:

- The bottle already runs MangoHud, a class C layer, and VKD3D-Proton and Wine are themselves
  in-process. Class C is therefore technically the same as tooling already in use. But it is
  a *visual-modifying* layer, and that is the owner's call to make for an online account, not
  the lab's.
- **Decision (owner, 2026-11-28):** the live path stays out of process (classes A-B). Class C
  is not authorized. Phase 3 starts on an offline Vulkan application.
- The baseline (Phase 1) runs the unmodified game with MangoHud, which the bottle already
  enables. It only changes MangoHud's log folder through the environment, for that session.
- Blizzard's current terms of use should be read by the owner before any live test. The lab
  makes no claim about whether a given tool is tolerated.

## Binaries and remote code

- Every third-party source is fetched by commit and hash through Nix
  (`nix/dlss-nr-runtime.nix`) and built locally. No prebuilt release binaries are used.
- Upstream's `scripts/fetch_python.py` and `scripts/fetch_dxvk.py` (Windows release tooling)
  are not used.
- Remote scripts are read before they run. So far the lab has run only the probe
  (`coopmat_probe.c`) and the network benchmark (`gpu_report_network.py`), after an audit:
  - neither opens a network connection;
  - the only subprocesses are the probe calling the benchmark, and the benchmark calling
    itself;
  - the only file either writes is `nr-gpu-report.txt` in the working directory.
