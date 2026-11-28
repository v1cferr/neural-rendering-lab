# Neural Rendering Lab

An experimental lab for real-time **neural rendering** on an **Intel Arc B580** (Xe2/Battlemage,
XMX) under **Linux**, with *World of Warcraft: Forever* as the target. The reference point is
NVIDIA's DLSS 5 Neural Rendering: a network that redraws a frame's lighting, materials and fine
detail, rather than upscaling or interpolating it.

Everything is reproducible through a Nix flake, isolated from the host system, and measured
rather than assumed.

## Status (2026-11-28)

| Phase                                   | State                                                          | Evidence                                                         |
| --------------------------------------- | -------------------------------------------------------------- | ---------------------------------------------------------------- |
| 0. Environment discovery                | Done                                                           | [docs/environment.md](docs/environment.md), `nix run .#diagnose` |
| Survey of implementations               | Done                                                           | [docs/candidates.md](docs/candidates.md)                         |
| XMX validated, network cost measured    | Done, with random weights                                      | [docs/network-cost.md](docs/network-cost.md)                     |
| 1. WoW baseline                         | Waiting on the owner: game session needed                      | [ROADMAP.md](ROADMAP.md)                                         |
| 2. Static neural rendering of WoW shots | Blocked: weight authorization ([docs/legal.md](docs/legal.md)) |                                                                  |
| 3. Real-time                            | Not started                                                    |                                                                  |

Key findings so far:

- WoW Forever runs **Direct3D 12 through VKD3D-Proton**, not DXVK.
- Mesa ANV 26.1.8 exposes cooperative matrix on the B580: 8x16x16 fp16/bf16 and 8x16x32 int8,
  no FP8. It reaches about 74 TFLOP/s fp16, 7x the vector units.
- The only Linux-capable DLSS 5 NR reimplementation runs here. Its network costs 14-15 ms
  (small model, render scale 0.4) to 87 ms (full 1440p) per frame, before the game's own
  frame.
- Its weights would have to be extracted from NVIDIA's DLL. The lab does not do that without
  an explicit decision by the owner.

## Usage

```bash
nix develop                 # Vulkan tools, shader compilers, Python+NumPy, intel_gpu_top, markdownlint
nix flake check
nix run .#diagnose          # environment snapshot -> results/environment/*.json
nix run .#bench-network     # XMX cost of the DLSS-NR topology with random weights -> results/network/*.json
nix build .#coopmat-list    # list cooperative-matrix shapes per Vulkan device
nix run .#baseline          # one WoW session via Bottles: MangoHud + GPU sampling, summarized per scenario
nix run .#sample-gpu -- --match 'Wow\.exe' --out gpu.csv   # rootless xe telemetry
nix run .#summarize-run -- --mangohud LOG.csv --gpu gpu.csv --out results/baseline/
```

`nix run .#render`, `.#benchmark` and `.#launch` are planned. Each one lands only when its
backend works ([ROADMAP.md](ROADMAP.md)).

## Ground rules

- Nothing is installed globally. The host's Mesa, NixOS configuration and Bottles settings are
  never modified, and the lab never runs `nixos-rebuild`.
- Third-party code is fetched by commit and hash and built locally. Prebuilt releases are not
  used.
- No weights, game files, NVIDIA binaries or credentials are ever committed (`.gitignore`
  enforces it).
- Nothing touches the online game client's process, memory or files without an explicit
  decision; see [docs/legal.md](docs/legal.md).
- Results are labelled as **measured locally** or **reported** by others.

## Layout

```text
flake.nix, flake.lock   the environment and the commands (nixpkgs pinned to the host's revision)
nix/                    package definitions (coopmat-list, the pinned upstream runtime)
src/                    the lab's own code
scripts/                diagnose, benchmarks
docs/                   findings, one file per question
results/                structured results (JSON), committed as evidence
benchmarks/raw/         raw captures (git-ignored)
configs/profiles/       quality/performance profiles, once measured
screenshots/            original and rendered captures (git-ignored unless curated)
models/                 local weights (git-ignored)
upstream/               local checkouts for reading upstream code (git-ignored)
```

## License

MIT for the lab's own code ([LICENSE](LICENSE)). Third-party projects keep their licences. See
[docs/candidates.md](docs/candidates.md).
