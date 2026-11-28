# shellcheck shell=bash
# baseline: one WoW session through Bottles, with per-session MangoHud logging and GPU sampling.
#
# Nothing persistent changes: MangoHud's settings reach the game through the environment Bottles
# inherits (docs/environment.md), bottle.yml and Config.wtf are only read, and the game is started
# by the dotfiles' own launcher. Each MangoHud recording (Shift_L+F2, stopped automatically after
# --duration) becomes one scenario, labelled in the order given by --scenarios.
#
#   nix run .#baseline -- --scenarios city,forest,water,night,dungeon,crowd,pan [--duration 60]

set -euo pipefail

SCENARIOS="city,forest,water,night,dungeon,crowd,pan"
DURATION=60
HZ=10
FLAVOR="_forever_"
BOTTLE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/bottles/bottles/Battlenet"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scenarios) SCENARIOS="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --hz) HZ="$2"; shift 2 ;;
    -h | --help)
      echo "usage: baseline [--scenarios a,b,c] [--duration SECONDS] [--hz N]"
      exit 0 ;;
    *) echo "baseline: unknown argument: $1" >&2; exit 2 ;;
  esac
done

log() { printf '[baseline] %s\n' "$*" >&2; }
die() { log "$*"; exit 1; }

[[ -f flake.nix && -d results ]] || die "run it from the lab's root (results/ and flake.nix not here)"

# ------------------------------------------------------------------ preflight
# Wow.exe started by an already-running Battle.net inherits ITS environment, not ours.
if pgrep -f 'Battle\.net\.exe' >/dev/null || pgrep -f 'Wow\.exe' >/dev/null; then
  die "Battle.net or WoW is already running: close both, so the game inherits this session's settings"
fi
log "busiest processes now (a timing run beside them measures a loaded machine):"
ps -eo pcpu=,comm= --sort=-pcpu | head -5 | sed 's/^/[baseline]   /' >&2
log "swap in use: $(awk '/SwapTotal/{t=$2} /SwapFree/{f=$2} END{printf "%.1f GiB", (t-f)/1048576}' /proc/meminfo)"

# The launcher the dotfiles declare (a store path behind the .desktop entry), else bottles-cli.
LAUNCH=()
IFS=: read -r -a dirs <<<"${XDG_DATA_DIRS:-/run/current-system/sw/share}:${XDG_DATA_HOME:-$HOME/.local/share}"
for d in "${dirs[@]}"; do
  f="$d/applications/bottles-world-of-warcraft.desktop"
  if [[ -r "$f" ]]; then
    read -r -a LAUNCH <<<"$(sed -n 's/^Exec=//p' "$f" | head -1)"
    break
  fi
done
if [[ ${#LAUNCH[@]} -eq 0 ]]; then
  command -v bottles-cli >/dev/null || die "neither the WoW launcher entry nor bottles-cli was found"
  LAUNCH=(bottles-cli run -b "$(sed -n 's/^Name: //p' "$BOTTLE_DIR/bottle.yml")" -p "World of Warcraft")
fi

# ------------------------------------------------------------------ session
TS=$(date -u +%Y%m%dT%H%M%SZ)
RAW="$PWD/benchmarks/raw/baseline/$TS"
OUT="$PWD/results/baseline/$TS"
mkdir -p "$RAW/mangohud" "$OUT"

diagnose --out "$RAW" >/dev/null 2>&1 || log "diagnose failed; continuing without the snapshot"

WOW_DIR=$(readlink -f "$BOTTLE_DIR/drive_c/Program Files (x86)/World of Warcraft/$FLAVOR" || true)
CFG="$WOW_DIR/WTF/Config.wtf"
# The settings in force, read-only: resolution, sync, scale, quality and the upscaler.
grep -iE '^SET (gx[A-Za-z]*|vsync|renderscale|maxFPS[A-Za-z]*|graphics[A-Za-z]*|ffx[A-Za-z]*|Resample[A-Za-z]*|LowLatencyMode|GxApi)' \
  "$CFG" 2>/dev/null | tr -d '\r' >"$RAW/config-wtf-graphics.txt" || true

export MANGOHUD_CONFIG="read_cfg,output_folder=$RAW/mangohud,log_duration=$DURATION"
log "session $TS: MangoHud logs to $RAW/mangohud, $DURATION s per recording"
log "launching: ${LAUNCH[*]}"
"${LAUNCH[@]}" >"$RAW/launcher.log" 2>&1 &

log "waiting for Wow.exe (log in through Battle.net and press Play) ..."
for _ in $(seq 1 600); do pgrep -f 'Wow\.exe' >/dev/null && break; sleep 1; done
pgrep -f 'Wow\.exe' >/dev/null || die "Wow.exe did not appear within 10 minutes"

sample-gpu --match 'Wow\.exe' --hz "$HZ" --out "$RAW/gpu.csv" &
SAMPLER=$!
trap 'kill "$SAMPLER" 2>/dev/null || true' EXIT

IFS=, read -r -a LABELS <<<"$SCENARIOS"
log "Wow.exe is up. For each scenario, in this order: ${LABELS[*]}"
log "  get into position, press Shift_L+F2, play the route; logging stops by itself after $DURATION s."
log "Quit the game when done; this script waits for it."
while pgrep -f 'Wow\.exe' >/dev/null; do sleep 2; done
kill "$SAMPLER" 2>/dev/null || true
wait "$SAMPLER" 2>/dev/null || true

# ------------------------------------------------------------------ summarize
mapfile -t LOGS < <(find "$RAW/mangohud" -maxdepth 1 -name '*.csv' ! -name '*_summary.csv' | sort)
log "${#LOGS[@]} recording(s) for ${#LABELS[@]} scenario label(s)"
i=0
for f in "${LOGS[@]}"; do
  label="${LABELS[$i]:-extra-$i}"
  summarize-run --mangohud "$f" --gpu "$RAW/gpu.csv" --label "$label" --out "$OUT" || log "could not summarize $f"
  i=$((i + 1))
done
cp "$RAW/config-wtf-graphics.txt" "$OUT/" 2>/dev/null || true
log "raw: $RAW (git-ignored)   summaries: $OUT"
