# Network cost on the Arc B580 (random weights)

**Measured locally** on 2026-11-28 with `nix run .#bench-network` (runtime pinned at upstream
`f87f199`), Mesa 26.1.8, kernel 7.3.5. The game was not running; the Battle.net launcher was.
Raw data:
[`results/network/`](../results/network/).

Method: the DLSS 5 NR topology is built from tensor shapes, and its weights are random values
of the same magnitude range. The passes, shapes and kernels are those of a real frame, but the
output is noise. The time is the median GPU time of the network's captured graph over 30
frames, after 8 warm-up frames. Two separate processes were run, and the table gives the band
between them. The field is the network's input size after the vendor's padding rule.

## Time per frame for 2560x1440 output

| Render scale | Network input (frame -> field) | Network B, ms | Network A, ms | B ceiling, fps | A ceiling, fps |
| ------------ | ------------------------------ | ------------- | ------------- | -------------- | -------------- |
| 0.25         | 640x360 -> 640x384             | 7.5-9.1       | 14.7-14.9     | 110-133        | 67-68          |
| 0.40         | 1024x576 -> 1024x576           | 14.2-15.4     | 26.2-29.0     | 65-70          | 34-38          |
| 0.50         | 1280x720 -> 1344x768           | 23.1-25.9     | 41.5-48.9     | 39-43          | 20-24          |
| 0.75         | 1920x1080 -> 1920x1152         | 52.4-56.0     | 89.7-91.3     | 18-19          | 11             |
| 1.00         | 2560x1440 -> 2560x1472         | 86.7-87.2     | 148.4-155.8   | 11.5           | 6.4-6.7        |

- Network B (310.9.16's small model, 31 blocks) costs 0.52-0.59x network A (71 blocks).
  Upstream reports the same ratio.
- Card power averaged over a case is 80-88 W with B and 84-100 W with A. Those averages are
  diluted by host gaps. `nix run .#sample-gpu` at 5 Hz during network A at full size reads
  **up to about 155 W at 2850 MHz** while the network runs, and 65-90 W in the gaps.
  The 210 W cap is not reached, and the package stays at or below 59 °C.
- The network's work lands on the **render engine (rcs)**, not the compute engine (ccs). In
  a game it therefore queues behind, and competes with, the game's own rendering. It does not
  overlap with it.
- The "ceiling" is the network alone. It does **not** include the game's own frame, frame
  capture, pre-processing, composition, or the gaps between submissions. Upstream measured
  about 3 ms of those image passes on a B580 (reported, issue #51).
- 2560x1472 at scale 1.0 is NVIDIA's own operating point: per upstream's analysis, the vendor
  always runs at output size.

Sanity check against the community: upstream's players report network A at a 1280x720
window and 0.4 scale (a 320x512 field) at 8-9 ms on a B580 (reported, most likely on Intel's
Windows driver). The lab's first diagnostic run timed that same field at 11.6 ms for A and
7.5 ms for B (Mesa, one process, raw log not committed). So A is about 30 % slower here than
reported. The cause is open: driver, clock state, or the reporter's setup.

## What it means for the profiles

The neural pass runs **in series** with WoW on the same GPU. So a frame costs roughly
`WoW's GPU time + ~3 ms image passes + network`. WoW's own GPU time at 1440p is still unknown;
measuring it is Phase 1. With a placeholder of 6 ms:

| Profile (target)     | Feasible configuration (every frame) | Estimated fps | Verdict                                                                                      |
| -------------------- | ------------------------------------ | ------------- | -------------------------------------------------------------------------------------------- |
| Native               | no neural pass                       | WoW's own     | Reference                                                                                    |
| Performance (90-120) | B at 0.25                            | about 55-60   | **Not reachable** with the pass on every frame. Needs the pass every other frame, or no pass |
| Balanced (60-90)     | B at 0.25                            | about 55-60   | Borderline at best                                                                           |
| Quality (45-60)      | B at 0.4                             | about 40-43   | Close; depends on WoW's real cost                                                            |
| Ultra Experimental   | A at 1.0                             | about 6       | Screenshots and demos only                                                                   |

Quality does not scale with render scale the way it does for an upscaler. Upstream compared
its output with NVIDIA's own DLL on 19 frames (reported, `notes/phase76`). It found that a
lower render scale draws a **different** picture, not just a coarser one:

- Correlation of the change with NVIDIA's full-size output, network A: 0.99 at scale 1.0,
  0.93 at 0.75, 0.83 at 0.5 and 0.75 at 0.4.
- "Performance" profiles therefore trade fidelity to the reference look, not only sharpness.

These are projections from the network's cost, not game measurements. They become real
numbers once Phase 1's baseline exists and the pass has run in an actual pipeline.

## Not yet measured

- INT8 (the hardware supports 8x16x32 s8). Upstream keeps an exact INT8 kernel out of the
  graph and reports 2.7x on the bottleneck GEMM on an A-series card.
- fp16 accumulation (`-DACC16`): upstream reports about 1 % on Mesa.
- The clock governor's effect. The bench reads 1200 MHz idle before each case, and upstream
  holds the clock up via `XMX_LOW_LATENCY`. A sweep with the clock logged during the case is
  still to do.
- Contention with the game: the timings above ran on an otherwise idle GPU.
