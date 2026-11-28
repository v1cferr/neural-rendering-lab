#!/usr/bin/env python3
"""Time the DLSS-NR network topology on this GPU with RANDOM weights, at a given output size.

No NVIDIA file is read or needed: the network is built from tensor shapes alone
(MLX-DLSS's weight_spec.json, Apache-2.0) and filled with random values, so the passes, the
shapes and the kernels are those of a real frame while the picture is noise. This measures the
*cost* of the neural pass on the Arc B580's XMX units, which is what decides whether the
approach can ever be real-time here, independently of whether its weights may be used.

It drives upstream code (pinned checkout under upstream/dlss-nr-on-intel) and adds what the
upstream report lacks for this lab: the 2560x1440 output, a sweep of render scales, and the
card's energy, temperature and clock around every case, written as JSON.

    python3 scripts/bench_network.py [--output 2560x1440] [--scales 0.25,0.4,0.5,0.75,1.0]
                                     [--networks B,A] [--frames 30] [--warm 8] [--out DIR]
"""
from __future__ import annotations

import argparse
import datetime as dt
import glob
import json
import os
import pathlib
import platform
import statistics
import subprocess
import sys
import time

LAB = pathlib.Path(__file__).resolve().parents[1]
# NRL_UPSTREAM points at the pinned Nix build (nix run .#bench-network); the default is a local
# checkout under upstream/, for hacking on upstream itself.
UP = pathlib.Path(os.environ.get("NRL_UPSTREAM", LAB / "upstream" / "dlss-nr-on-intel"))
for sub in ("src/bench", "src/ref", "src/gpu"):
    sys.path.insert(0, str(UP / sub))


def die(msg: str, code: int = 1):
    print(f"bench_network: {msg}", file=sys.stderr)
    sys.exit(code)


class Card:
    """The xe card's hwmon and frequency files, read directly (no tool, no root)."""

    def __init__(self):
        cards = [c for c in glob.glob("/sys/class/drm/card[0-9]")
                 if pathlib.Path(c, "device/vendor").read_text().strip() == "0x8086"]
        if not cards:
            die("no Intel card under /sys/class/drm")
        dev = pathlib.Path(cards[0], "device")
        self.hwmon = pathlib.Path(glob.glob(str(dev / "hwmon/hwmon*"))[0])
        self.freq = dev / "tile0/gt0/freq0"

    def _read(self, path: pathlib.Path):
        try:
            return int(path.read_text().strip())
        except (OSError, ValueError):
            return None

    def energy_j(self):
        v = self._read(self.hwmon / "energy1_input")      # card energy, microjoules
        return None if v is None else v / 1e6

    def temp_c(self):
        v = self._read(self.hwmon / "temp2_input")        # package
        return None if v is None else v / 1000

    def act_mhz(self):
        return self._read(self.freq / "act_freq")


def git_rev(path: pathlib.Path, pinned: str | None = None):
    """HEAD of a checkout, or the revision a Nix build recorded in a file beside it."""
    if pinned and (path / pinned).is_file():
        return (path / pinned).read_text().strip()
    try:
        return subprocess.run(["git", "-C", str(path), "rev-parse", "HEAD"], capture_output=True,
                              text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def mesa_version():
    try:
        out = subprocess.run(["vulkaninfo", "--summary"], capture_output=True, text=True).stdout
    except OSError:
        return None
    for line in out.splitlines():
        if "driverInfo" in line:
            return line.split("=", 1)[1].strip()
    return None


def busy_processes(threshold=20.0):
    """Processes above `threshold` % CPU: a timing run beside them measures a loaded machine."""
    out = subprocess.run(["ps", "-eo", "pid=,pcpu=,comm="], capture_output=True, text=True).stdout
    hot = []
    for line in out.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and int(parts[0]) != os.getpid() and float(parts[1]) >= threshold \
                and parts[2] != "ps":
            hot.append(f"{parts[2]} {parts[1]}%")
    return hot


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--output", default="2560x1440", help="the game's output size, WxH")
    ap.add_argument("--scales", default="0.25,0.4,0.5,0.75,1.0", help="render scales to time")
    ap.add_argument("--networks", default="B,A")
    ap.add_argument("--frames", type=int, default=30)
    ap.add_argument("--warm", type=int, default=8)
    ap.add_argument("--out", default=str(pathlib.Path.cwd() / "results" / "network"))
    args = ap.parse_args()

    if not (UP / "work" / "libxmx.so").is_file():
        die(f"{UP}/work/libxmx.so is missing: build upstream first (docs/upstream.md)")
    out_w, out_h = (int(v) for v in args.output.lower().split("x"))
    scales = [float(s) for s in args.scales.split(",")]
    networks = [n.strip().upper() for n in args.networks.split(",")]

    import gpu_report_network as G          # upstream: synthetic(), measure(), runtime_or_exit()
    import nr_frame                         # upstream: network_geometry(), the vendor's padding

    hot = busy_processes()
    if hot:
        print(f"warning: busy processes, timings will be noisy: {', '.join(hot)}", file=sys.stderr)

    card = Card()
    runtime, device = G.runtime_or_exit()
    cases = []
    for scale in scales:
        w, h = max(1, round(out_w * scale)), max(1, round(out_h * scale))
        g = nr_frame.network_geometry(w, h)
        cases.append({"scale": scale, "frame": [w, h], "field": [g.network_width, g.network_height]})

    results = []
    for net in networks:
        t0 = time.perf_counter()
        weights = G.synthetic(net)
        print(f"network {net}: random weights made in {time.perf_counter() - t0:.1f} s", flush=True)
        for case in cases:
            fw, fh = case["field"]
            label = f"{fw}x{fh}"
            e0, c0, f0 = card.energy_j(), time.perf_counter(), card.act_mhz()
            times, _ = G.measure(runtime, weights, [(label, (fh, fw))], args.frames, args.warm)
            e1, c1, f1 = card.energy_j(), time.perf_counter(), card.act_mhz()
            ms = times[label]
            avg_w = (e1 - e0) / (c1 - c0) if e0 is not None and e1 is not None else None
            row = {**case, "network": net, "network_ms_median": round(ms, 3),
                   "network_fps_ceiling": round(1000 / ms, 1),
                   "card_avg_power_w_during_case": None if avg_w is None else round(avg_w, 1),
                   "card_energy_per_frame_j_estimate": None if avg_w is None else round(avg_w * ms / 1000, 3),
                   "act_mhz_before_after": [f0, f1], "pkg_temp_c_after": card.temp_c()}
            results.append(row)
            print(f"  {net} scale {case['scale']:<5} frame {case['frame'][0]}x{case['frame'][1]:<5} "
                  f"field {label:<10} {ms:7.2f} ms  ({1000 / ms:6.1f} fps ceiling)  "
                  f"~{row['card_avg_power_w_during_case']} W  {card.temp_c()} C", flush=True)
        del weights

    report = {
        "kind": "network-cost-random-weights",
        "timestamp": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "lab_commit": git_rev(pathlib.Path.cwd()),
        "upstream": {"dlss-nr-on-intel": git_rev(UP, "UPSTREAM_REV"),
                     "mlx-dlss": git_rev(UP / "work" / "mlx-dlss", None) if not (UP / "MLX_DLSS_REV").is_file()
                     else (UP / "MLX_DLSS_REV").read_text().strip(),
                     "source": str(UP)},
        "device": device, "driver": mesa_version(), "kernel": platform.release(),
        "weights": "random (shapes from MLX-DLSS weight_spec.json); no NVIDIA data",
        "output": [out_w, out_h], "frames": args.frames, "warm": args.warm,
        "timing": "median GPU time of the network's captured graph (upstream measure())",
        "busy_processes_at_start": hot,
        "notes": ["network time only: the game's frame, capture, pre/post passes and composition come on top",
                  "power is the card average over the whole case incl. warm-up and host gaps"],
        "results": results,
    }
    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    path = out / f"network-{out_w}x{out_h}-{dt.datetime.now(dt.timezone.utc):%Y%m%dT%H%M%SZ}.json"
    path.write_text(json.dumps(report, indent=2) + "\n")
    print(f"wrote {path}")


if __name__ == "__main__":
    main()
