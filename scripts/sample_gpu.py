#!/usr/bin/env python3
"""Rootless GPU telemetry for the xe driver: per-process engine busy %, VRAM, clock, power, temps.

intel_gpu_top (i915 only in this version) and the xe PMU (needs perf_event_paranoid <= 0)
are unavailable here, so this reads what a user may read without privileges:

- /proc/<pid>/fdinfo/* of the matching processes: xe's drm-cycles-<engine> against
  drm-total-cycles-<engine> gives each engine's busy share for that client, and
  drm-resident-vram0 its VRAM. Clients are deduplicated by drm-client-id.
- the card's hwmon: energy1 (card energy, so power = d(energy)/dt), temperatures, fan;
- tile0/gt0/freq0: actual and requested GPU clock.

    sample-gpu --match Wow.exe --hz 10 --out benchmarks/raw/gpu.csv [--duration 60]
    sample-gpu --pid 1234

It only reads; nothing is written except the CSV. Stop it with Ctrl+C.
"""
from __future__ import annotations

import argparse
import csv
import glob
import os
import pathlib
import re
import signal
import sys
import time

ENGINES = ("rcs", "ccs", "bcs", "vcs", "vecs")
UNIT = {"B": 1, "KiB": 1024, "MiB": 1024**2, "GiB": 1024**3}


def find_card():
    for card in sorted(glob.glob("/sys/class/drm/card[0-9]")):
        dev = pathlib.Path(card, "device")
        try:
            if (dev / "vendor").read_text().strip() == "0x8086" and (dev / "driver").resolve().name == "xe":
                return dev
        except OSError:
            continue
    sys.exit("sample-gpu: no xe card found")


def read_int(path):
    """A sensor read; any failure is one empty cell, never the end of a run. The xe hwmon
    files raised mid-read during a game session (inside the text decode), so OSError and
    ValueError alone were not enough."""
    try:
        return int(pathlib.Path(path).read_bytes().decode("ascii", "replace").strip())
    except Exception:  # noqa: BLE001 - deliberate: telemetry must outlive a bad read
        return None


def match_pids(pattern: str | None, pid: int | None):
    if pid:
        return [pid]
    rx = re.compile(pattern, re.I)
    found = []
    for d in glob.glob("/proc/[0-9]*"):
        try:
            cmd = pathlib.Path(d, "cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace")
        except OSError:
            continue
        if rx.search(cmd) and int(d[6:]) != os.getpid():
            found.append(int(d[6:]))
    return found


def client_stats(pids, pdev):
    """{client_id: {"cycles": {eng: (busy, total)}, "capacity": {eng: n}, "vram": bytes}}"""
    clients = {}
    for pid in pids:
        for fd in glob.glob(f"/proc/{pid}/fdinfo/*"):
            try:
                text = pathlib.Path(fd).read_text()
            except OSError:
                continue
            if "drm-driver:\txe" not in text or f"drm-pdev:\t{pdev}" not in text:
                continue
            kv = dict(line.split(":\t", 1) for line in text.splitlines() if ":\t" in line)
            cid = kv.get("drm-client-id")
            if cid is None or cid in clients:
                continue
            c = {"cycles": {}, "capacity": {}, "vram": 0}
            for eng in ENGINES:
                if f"drm-cycles-{eng}" in kv:
                    c["cycles"][eng] = (int(kv[f"drm-cycles-{eng}"]), int(kv[f"drm-total-cycles-{eng}"]))
                    c["capacity"][eng] = int(kv.get(f"drm-engine-capacity-{eng}", "1"))
            m = re.match(r"(\d+)\s*(\w+)?", kv.get("drm-resident-vram0", "0"))
            if m:
                c["vram"] = int(m.group(1)) * UNIT.get(m.group(2) or "B", 1)
            clients[cid] = c
    return clients


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    who = ap.add_mutually_exclusive_group(required=True)
    who.add_argument("--match", help="regex over /proc/*/cmdline, e.g. 'Wow\\.exe'")
    who.add_argument("--pid", type=int)
    ap.add_argument("--hz", type=float, default=10.0)
    ap.add_argument("--duration", type=float, default=0, help="seconds; 0 = until Ctrl+C")
    ap.add_argument("--out", required=True, help="CSV path")
    args = ap.parse_args()

    dev = find_card()
    pdev = dev.resolve().name
    hw = pathlib.Path(glob.glob(str(dev / "hwmon/hwmon*"))[0])
    freq = dev / "tile0/gt0/freq0"
    period = 1.0 / args.hz

    stop = False

    def on_signal(*_):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    out = pathlib.Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    cols = (["t_s", "unix_s", "pids", "clients"] + [f"busy_{e}_pct" for e in ENGINES]
            + ["vram_resident_mib", "act_mhz", "cur_mhz", "card_power_w",
               "temp_pkg_c", "temp_vram_c", "fan_rpm"])
    prev, prev_e, t0 = None, None, time.monotonic()
    rows = 0
    with out.open("w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(cols)
        while not stop:
            tick = time.monotonic()
            pids = match_pids(args.match, args.pid)
            stats = client_stats(pids, pdev)
            energy = read_int(hw / "energy1_input")
            busy = {}
            if prev is not None:
                for eng in ENGINES:
                    db = dt = 0
                    cap = 1
                    for cid, c in stats.items():
                        if eng in c["cycles"] and cid in prev and eng in prev[cid]["cycles"]:
                            db += c["cycles"][eng][0] - prev[cid]["cycles"][eng][0]
                            dt = max(dt, c["cycles"][eng][1] - prev[cid]["cycles"][eng][1])
                            cap = c["capacity"][eng]
                    busy[eng] = round(100.0 * db / (dt * cap), 1) if dt > 0 else None
                power = None
                if energy is not None and prev_e is not None:
                    power = round((energy - prev_e[0]) / 1e6 / (tick - prev_e[1]), 1)
                w.writerow([round(tick - t0, 3), round(time.time(), 3), " ".join(map(str, pids)), len(stats)]
                           + [busy.get(e) for e in ENGINES]
                           + [round(sum(c["vram"] for c in stats.values()) / 2**20, 1),
                              read_int(freq / "act_freq"), read_int(freq / "cur_freq"), power,
                              (read_int(hw / "temp2_input") or 0) / 1000,
                              (read_int(hw / "temp3_input") or 0) / 1000,
                              read_int(hw / "fan1_input")])
                rows += 1
                if rows % int(max(1, args.hz)) == 0:
                    fh.flush()
            prev, prev_e = stats, (energy, tick)
            if args.duration and tick - t0 >= args.duration:
                break
            time.sleep(max(0.0, period - (time.monotonic() - tick)))
    print(f"sample-gpu: {rows} samples -> {out}", file=sys.stderr)


if __name__ == "__main__":
    main()
