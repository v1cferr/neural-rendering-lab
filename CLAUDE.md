# Neural Rendering Lab: rules for agents

Refines the machine-wide rules (`/etc/claude-code/CLAUDE.md`); it never contradicts them.

## What this is

An experimental lab: neural rendering (DLSS 5 NR-style) on an Intel Arc B580 under NixOS, with
WoW Forever as the target. State and plan: `README.md`, `ROADMAP.md`; facts: `docs/`.

## Hard rules

- **Weights**: never include, download, extract or automate extraction of NVIDIA-derived weights
  (`nvngx_dlssnr.dll`, `dlssnr-*.safetensors`). The owner decided against them on 2026-11-28
  (`docs/legal.md`). Cost measurements use random weights (`nix run .#bench-network`).
- **The game**: nothing runs inside, or modifies, the WoW client, its folder or its memory.
  Live experiments go out of process first (`docs/legal.md`, integration classes A-B). An
  in-process Vulkan layer was not authorized (2026-11-28).
- **The host**: no global installs, no `sudo`, no `nixos-rebuild`, no changes to the host's
  Mesa or Bottles settings. The lab uses the host ICDs; nixpkgs stays locked to the host's
  revision (`nixos-version --revision`).
- **Third-party code**: fetched by commit and hash in `nix/`, built locally. Audit a script
  before running it. `upstream/` holds read-only local checkouts, git-ignored.
- **Results**: label every number "measured locally" or "reported". Commit structured
  evidence to `results/`; raw captures go to `benchmarks/raw/` (git-ignored). Never invent or
  extrapolate a measurement into a claim.

## Measuring

- Before a game session: `signalsift.service` (user unit) spawns `llama-server` fully on the
  GPU (3.4 GiB VRAM, compute engine ~90 % busy). Stop it for the session
  (`systemctl --user stop signalsift.service`) and say so in the results.

- Before timing: `ps -eo pcpu,comm --sort=-pcpu | head` (Steam's fossilize and browsers skew
  results), and note swap use. Run at least two processes and quote a band.
- One variable at a time; record the clock (`sample-gpu`) beside any timing.
- `intel_gpu_top` does not support xe here; use `nix run .#sample-gpu`.

## Conventions

- Atomic commits: one change per commit, tool and its data in separate commits.
- Markdown tables aligned (MD055/MD060, `.markdownlint.jsonc`); check with
  `nix develop -c markdownlint-cli2 <file>`.
- Shell goes through `writeShellApplication`, so shellcheck gates the build.
