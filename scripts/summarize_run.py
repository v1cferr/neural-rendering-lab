#!/usr/bin/env python3
"""Summarize a MangoHud per-frame log, optionally joined with a sample-gpu CSV, into JSON.

MangoHud's own *_summary.csv is not used: on this stack (MangoHud 0.8.3, xe) it reports a 0.1 %
minimum of 3.6e-06 fps and an average of 0.0, and its gpu_load and gpu_vram_used columns are
always 0 (it cannot read xe). Everything here is computed from the per-frame frametimes, and
the GPU side comes from `sample-gpu`.

MangoHud 0.8.3 also writes some frames with frametime ~2.75e8 ms and fps ~3.6e-06 (an underflow):
the `elapsed` column (ns) shows a real stall there, so those frametimes are rebuilt from the
elapsed difference instead of dropped, which would hide a stutter. The count is reported.

Definitions (stated, because "1 % low" has several in circulation):
- avg_fps            = frames / sum(frametime)
- low_1pct_fps       = 1000 / mean of the slowest 1 % of frametimes   (the "average of the worst")
- low_0_1pct_fps     = same with the slowest 0.1 %
- p95/p99/p99_9_ms   = frametime percentiles (nearest-rank)
- gpu_bound_heuristic: render-engine busy >= 90 % while frames are produced; a heuristic, the
  definitive test is a render-scale change (ROADMAP Phase 1).

    summarize-run --mangohud LOG.csv [--gpu sample.csv] [--label city] [--skip-s 2] --out results/baseline/
"""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import math
import pathlib
import re
import statistics
import sys


def read_mangohud(path: pathlib.Path):
    with path.open(newline="") as fh:
        rows = list(csv.reader(fh))
    try:
        hi = next(i for i, r in enumerate(rows) if "frametime" in r and "fps" in r)
    except StopIteration:
        sys.exit(f"summarize-run: no 'fps,frametime' header in {path}")
    system = dict(zip(rows[0], rows[1])) if hi >= 2 else {}
    head = rows[hi]
    frames = [dict(zip(head, r)) for r in rows[hi + 1:] if len(r) == len(head)]
    return system, frames


def frametimes(frames):
    """Per-frame ms, with MangoHud's underflowed values rebuilt from the elapsed column."""
    out, fixed = [], 0
    prev_el = None
    for f in frames:
        try:
            ft = float(f["frametime"])
        except (KeyError, ValueError):
            continue
        try:
            el = float(f["elapsed"])
        except (KeyError, ValueError):
            el = None
        if ft > 60_000 or ft <= 0:                     # a minute per frame is not a frame
            if el is not None and prev_el is not None and el > prev_el:
                ft = (el - prev_el) / 1e6
                fixed += 1
            else:
                prev_el = el
                continue
        out.append(ft)
        prev_el = el
    return out, fixed


def pct(sorted_vals, p):
    if not sorted_vals:
        return None
    k = max(0, min(len(sorted_vals) - 1, math.ceil(p / 100 * len(sorted_vals)) - 1))
    return sorted_vals[k]


def worst_mean(sorted_vals, frac):
    n = max(1, int(len(sorted_vals) * frac))
    return statistics.fmean(sorted_vals[-n:])


def col(frames, name):
    out = []
    for f in frames:
        try:
            out.append(float(f[name]))
        except (KeyError, ValueError):
            pass
    return out


def recording_window(path: pathlib.Path, duration_s: float):
    """(start, end) in unix seconds from MangoHud's `<app>_YYYY-MM-DD_HH-MM-SS.csv` (local time)."""
    m = re.search(r"_(\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2})\.csv$", path.name)
    if not m:
        return None
    start = dt.datetime.strptime(m.group(1), "%Y-%m-%d_%H-%M-%S").timestamp()  # naive = local
    return start, start + duration_s


def summarize_gpu(path: pathlib.Path, window=None):
    with path.open(newline="") as fh:
        rows = [r for r in csv.DictReader(fh) if r.get("clients") not in (None, "", "0")]
    if window and rows and "unix_s" in rows[0]:
        lo, hi = window
        rows = [r for r in rows if lo <= float(r["unix_s"]) <= hi]
    if not rows:
        return {"samples": 0, "note": "no sample had a GPU client of the matched process"
                + (" inside the recording's window" if window else "")}

    def stats(key):
        vals = [float(r[key]) for r in rows if r.get(key) not in (None, "", "None")]
        if not vals:
            return None
        vals.sort()
        return {"mean": round(statistics.fmean(vals), 1), "p5": pct(vals, 5), "p95": pct(vals, 95),
                "max": vals[-1]}

    return {"samples": len(rows),
            "busy_rcs_pct": stats("busy_rcs_pct"), "busy_ccs_pct": stats("busy_ccs_pct"),
            "busy_bcs_pct": stats("busy_bcs_pct"), "vram_resident_mib": stats("vram_resident_mib"),
            "act_mhz": stats("act_mhz"), "card_power_w": stats("card_power_w"),
            "temp_pkg_c": stats("temp_pkg_c"), "temp_vram_c": stats("temp_vram_c")}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mangohud", required=True, type=pathlib.Path)
    ap.add_argument("--gpu", type=pathlib.Path, help="sample-gpu CSV covering the same run")
    ap.add_argument("--label", default=None, help="scenario name")
    ap.add_argument("--skip-s", type=float, default=2.0, help="seconds dropped at the start (warm-up)")
    ap.add_argument("--out", required=True, type=pathlib.Path, help="output directory")
    args = ap.parse_args()

    system, frames = read_mangohud(args.mangohud)
    ft_all, fixed = frametimes(frames)
    if not ft_all:
        sys.exit("summarize-run: no frames")
    # drop the warm-up by accumulated frametime, which does not depend on the elapsed column's unit
    acc, start = 0.0, 0
    for i, t in enumerate(ft_all):
        if acc >= args.skip_s * 1000:
            start = i
            break
        acc += t
    ft = ft_all[start:]
    s = sorted(ft)
    total_ms = sum(ft)

    def r(v, n=2):
        return None if v is None else round(v, n)

    result = {
        "kind": "run-summary",
        "label": args.label,
        "created": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "source": {"mangohud": args.mangohud.name, "gpu": args.gpu.name if args.gpu else None},
        "system_reported_by_mangohud": system,
        "frames": len(ft), "dropped_warmup_frames": start,
        "frametimes_rebuilt_from_elapsed": fixed, "duration_s": r(total_ms / 1000, 1),
        "fps": {"avg": r(1000 * len(ft) / total_ms, 1),
                "low_1pct": r(1000 / worst_mean(s, 0.01), 1),
                "low_0_1pct": r(1000 / worst_mean(s, 0.001), 1)},
        "frametime_ms": {"mean": r(statistics.fmean(ft)), "median": r(pct(s, 50)),
                         "p95": r(pct(s, 95)), "p99": r(pct(s, 99)), "p99_9": r(pct(s, 99.9)),
                         "max": r(s[-1]), "stdev": r(statistics.pstdev(ft))},
        "cpu": {"load_pct_mean": r(statistics.fmean(col(frames, "cpu_load")) if col(frames, "cpu_load") else None, 1),
                "temp_c_mean": r(statistics.fmean(col(frames, "cpu_temp")) if col(frames, "cpu_temp") else None, 1)},
        "ram_gib_mean": r(statistics.fmean(col(frames, "ram_used")) if col(frames, "ram_used") else None),
        "swap_gib_mean": r(statistics.fmean(col(frames, "swap_used")) if col(frames, "swap_used") else None),
    }
    if args.gpu:
        # the window spans every logged frame, warm-up included, so it matches the file's clock
        window = recording_window(args.mangohud, sum(ft_all) / 1000)
        g = summarize_gpu(args.gpu, window)
        g["window_unix_s"] = None if window is None else [round(window[0], 1), round(window[1], 1)]
        result["gpu"] = g
        rcs = (g.get("busy_rcs_pct") or {}).get("mean")
        result["gpu_bound_heuristic"] = None if rcs is None else rcs >= 90
    args.out.mkdir(parents=True, exist_ok=True)
    name = f"{args.label or args.mangohud.stem}.json"
    (args.out / name).write_text(json.dumps(result, indent=2) + "\n")
    f, t = result["fps"], result["frametime_ms"]
    print(f"{args.label or args.mangohud.stem}: {result['frames']} frames, avg {f['avg']} fps, "
          f"1% low {f['low_1pct']}, 0.1% low {f['low_0_1pct']}, frametime p95 {t['p95']} / p99 {t['p99']} ms"
          + (f", rcs busy {rcs} %" if args.gpu and rcs is not None else "")
          + f" -> {args.out / name}")


if __name__ == "__main__":
    main()
