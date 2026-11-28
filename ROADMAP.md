# Roadmap

Each step follows the same loop: investigate, form a hypothesis, make the smallest change,
measure, compare with the baseline, document. Items marked **(owner)** need the owner at the
machine or a decision only the owner can make.

## Phase 0: Environment (done)

- [x] Diagnostic script: `nix run .#diagnose`, see [docs/environment.md](docs/environment.md)
- [x] Cooperative-matrix shapes enumerated: `coopmat-list`
- [x] XMX verified exact and fast: about 74 TFLOP/s fp16
- [x] WoW's real API: D3D12 via VKD3D-Proton

## Phase 1: Baseline (next)

Tooling (done, all rootless, nothing persistent changes):

- [x] `nix run .#sample-gpu`: per-engine GPU busy % from the game's DRM `fdinfo`, plus clock,
  card power, temperatures and VRAM, into CSV. It replaces `intel_gpu_top` (i915 only here)
  and MangoHud's GPU columns (always 0 on xe).
- [x] `nix run .#summarize-run`: FPS, 1 % and 0.1 % lows, frametime percentiles, joined with
  the GPU samples of the same window. MangoHud's own summary is broken on this stack.
- [x] `nix run .#baseline`: starts WoW through the dotfiles' Bottles launcher. It passes
  `MANGOHUD_CONFIG` for that session only, follows `Wow.exe` with the sampler, and writes one
  summary per recording into `results/baseline/<session>/`.

Game session **(owner)**:

- [ ] Close Battle.net, then run `nix run .#baseline` from the lab's root.
- [ ] In WoW, settings fixed for the whole baseline:
  - fullscreen 2560x1440, **vsync off**, no frame cap (or a fixed one, written down);
  - one graphics preset kept for all scenarios;
  - render scale 100 %.

  Today's config is 2518x1380 windowed with vsync on, which would hide the GPU's real cost.
  The script records the settings in force (`config-wtf-graphics.txt`) but never edits them.
- [ ] Seven scenarios, 60 s each, the same route every time, in this order (the order labels
  the recordings). `Shift_L+F2` starts each recording, and it stops by itself:
  1. busy city
  2. dense forest
  3. water and reflections
  4. night
  5. dungeon
  6. many players and effects
  7. continuous camera pan
- [ ] CPU- or GPU-bound per scenario: GPU busy % against frametime, then the same route at
  render scale 50 % (if fps barely moves, the game is CPU-bound).

## Phase 2: Static neural rendering

- [ ] **(owner)** Decide on the DLSS 5 NR weights ([docs/legal.md](docs/legal.md)). Without
  them, the DLSS-NR path stays a cost measurement only.
- [ ] **(owner)** Capture screenshots of the seven scenarios: with UI, and with UI hidden
  (`Alt+Z`). They go in `screenshots/original/` (git-ignored).
- [ ] `nix run .#render`: offline processing of a screenshot through:
  - (a) DLSS-NR network A/B at several render scales and intensities, only if authorized;
  - (b) a freely licensed neural restoration model on ncnn-vulkan, labelled as restoration.
- [ ] Side-by-side comparisons; per-image latency, VRAM and energy; artifact review covering
  UI, text, minimap, characters, armour, foliage and art style.

## Phase 3: Real time

Tried in this order, out of the game's process first ([docs/legal.md](docs/legal.md#integration-options-for-wow)):

1. An offline Vulkan demo application through upstream's layer, to validate the live pipeline
   with nothing at stake.
2. Compositor-side: a nested gamescope or a dmabuf screencopy client running the pass out of
   process, aiming for zero copy.
3. External capture over PipeWire as the fallback.
4. **(owner)** An in-process Vulkan layer below VKD3D-Proton, only if explicitly authorized.

## Phase 4: Performance engineering

One variable at a time, against the baseline: network A vs B; render scale; INT8 bottleneck
(8x16x32 s8 is available); fp16 accumulation; pass every other frame with motion carry;
clock-governor hint; pipeline caching; async compute against the game's queue; zero copy.

## Phase 5: Profiles and the Pareto frontier

`configs/profiles/{native,performance,balanced,quality,ultra}.toml` are derived from measured
results, not targets. [docs/network-cost.md](docs/network-cost.md) already shows that a
per-frame pass cannot meet the 90-120 fps Performance target on this GPU.
`nix run .#launch -- --profile …` lands only if a live path works and is authorized.
