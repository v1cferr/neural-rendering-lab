# shellcheck shell=bash
# baseline: one WoW session through Bottles, with per-session MangoHud logging and GPU sampling.
#
# Nothing persistent changes: MangoHud's settings reach the game through the environment Bottles
# inherits (docs/environment.md), bottle.yml and Config.wtf are only read, and the game is started
# by the dotfiles' own launcher. Each MangoHud recording (Shift_L+F2, stopped automatically after
# --duration) becomes one scenario, labelled in the order given by --scenarios.
#
#   nix run .#baseline -- --scenarios city,forest,water,night,dungeon,crowd,pan [--duration 60]
#   nix run .#baseline -- --summarize 20261128T153201Z  # only (re)summarize a recorded session
#   nix run .#baseline -- --resume 20261128T153201Z   # re-attach to a session whose Battle.net
#                                                      # is still open (it carries that session's env)

set -euo pipefail

SCENARIOS="city,forest,water,night,dungeon,crowd,pan"
DURATION=60
HZ=10
FLAVOR="_forever_"
WAIT_MIN=60
RESUME=""
SUMMARIZE=""
MIN_S=30
BOTTLE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/bottles/bottles/Battlenet"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scenarios) SCENARIOS="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --hz) HZ="$2"; shift 2 ;;
    --wait) WAIT_MIN="$2"; shift 2 ;;
    --resume) RESUME="$2"; shift 2 ;;
    --summarize) SUMMARIZE="$2"; shift 2 ;;
    --min-seconds) MIN_S="$2"; shift 2 ;;
    -h | --help)
      echo "usage: baseline [--scenarios a,b,c] [--duration SECONDS] [--hz N] [--wait MINUTES] [--min-seconds S] [--resume SESSION | --summarize SESSION]"
      exit 0 ;;
    *) echo "baseline: unknown argument: $1" >&2; exit 2 ;;
  esac
done

log() { printf '[baseline] %s\n' "$*" >&2; }
die() { log "$*"; exit 1; }

[[ -f flake.nix && -d results ]] || die "run it from the lab's root (results/ and flake.nix not here)"

WOW_DIR=$(readlink -f "$BOTTLE_DIR/drive_c/Program Files (x86)/World of Warcraft/$FLAVOR" || true)
CFG="$WOW_DIR/WTF/Config.wtf"
# The settings in force, read-only: resolution, sync, scale, quality and the upscaler.
snapshot_cfg() {
  grep -iE '^SET (gx[A-Za-z]*|vsync|renderscale|maxFPS[A-Za-z]*|graphics[A-Za-z]*|ffx[A-Za-z]*|Resample[A-Za-z]*|LowLatencyMode|GxApi)' \
    "$CFG" 2>/dev/null | tr -d '\r' >"$1" || true
}

if [[ -n "$SUMMARIZE" ]]; then
  RAW="$PWD/benchmarks/raw/baseline/$SUMMARIZE"
  OUT="$PWD/results/baseline/$SUMMARIZE"
  [[ -d "$RAW/mangohud" ]] || die "no session at $RAW"
fi

if [[ -n "$SUMMARIZE" ]]; then
  :
elif [[ -n "$RESUME" ]]; then
  # ------------------------------------------------------------------ resume
  TS="$RESUME"
  RAW="$PWD/benchmarks/raw/baseline/$TS"
  OUT="$PWD/results/baseline/$TS"
  [[ -d "$RAW/mangohud" ]] || die "no session at $RAW"
  pgrep -f 'Battle\.net\.exe' >/dev/null || die "Battle.net is not running: start a new session instead"
  # The running Battle.net must be the one this session launched, or Wow.exe would log elsewhere.
  bnet=$(pgrep -f 'Battle\.net\.exe --game' | head -1)
  if [[ -n "$bnet" ]] && ! tr '\0' '\n' <"/proc/$bnet/environ" 2>/dev/null | grep -q "output_folder=$RAW/mangohud"; then
    die "the running Battle.net was not started by session $TS (its MANGOHUD_CONFIG differs)"
  fi
  mkdir -p "$OUT"
  log "resuming session $TS"
else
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

  snapshot_cfg "$RAW/config-wtf-graphics.txt"

  export MANGOHUD_CONFIG="read_cfg,output_folder=$RAW/mangohud,log_duration=$DURATION"
  log "session $TS: MangoHud logs to $RAW/mangohud, $DURATION s per recording"
  log "launching: ${LAUNCH[*]}"
  "${LAUNCH[@]}" >"$RAW/launcher.log" 2>&1 &
fi

# ------------------------------------------------------------------ play
follow_game() {
  log "waiting up to $WAIT_MIN min for Wow.exe (log in through Battle.net and press Play) ..."
  for _ in $(seq 1 $((WAIT_MIN * 60))); do pgrep -f 'Wow\.exe' >/dev/null && break; sleep 1; done
  pgrep -f 'Wow\.exe' >/dev/null || die "Wow.exe did not appear within $WAIT_MIN min; Battle.net is still open: re-attach with --resume $TS"

  sample-gpu --match 'Wow\.exe' --hz "$HZ" --out "$RAW/gpu.csv" &
  SAMPLER=$!
  recording-notify "$RAW" --scenarios "$SCENARIOS" --min-seconds "$MIN_S" >"$RAW/recordings.log" 2>&1 &
  NOTIFIER=$!
  trap 'kill "$SAMPLER" "$NOTIFIER" 2>/dev/null || true' EXIT

  IFS=, read -r -a LABELS <<<"$SCENARIOS"
  log "Wow.exe is up. For each scenario, in this order: ${LABELS[*]}"
  log "  get into position, press Shift_L+F2, play the route; logging stops by itself after $DURATION s."
  log "Quit the game when done; this script waits for it."
  while pgrep -f 'Wow\.exe' >/dev/null; do sleep 2; done
  kill "$SAMPLER" 2>/dev/null || true
  wait "$SAMPLER" "$NOTIFIER" 2>/dev/null || true
  # WoW writes Config.wtf on exit, so this copy holds the settings the recordings actually used.
  snapshot_cfg "$RAW/config-wtf-graphics-after.txt"
}

[[ -n "$SUMMARIZE" ]] || follow_game

# ------------------------------------------------------------------ summarize
# Shift_L+F2 toggles, so a double press leaves recordings of a second or two. Those are not
# scenarios: anything shorter than --min-seconds is skipped and does not consume a label.
summarize_session() {
  local i=0 f secs label
  mapfile -t LOGS < <(find "$RAW/mangohud" -maxdepth 1 -name '*.csv' ! -name '*_summary.csv' | sort)
  IFS=, read -r -a LABELS <<<"$SCENARIOS"
  log "${#LOGS[@]} recording(s) for ${#LABELS[@]} scenario label(s), minimum $MIN_S s"
  mkdir -p "$OUT"
  for f in "${LOGS[@]}"; do
    secs=$(awk -F, 'NR > 3 && $2 > 0 && $2 < 60000 { t += $2 } END { printf "%d", t / 1000 }' "$f")
    if (( secs < MIN_S )); then
      log "skipped $(basename "$f"): ${secs} s"
      continue
    fi
    label="${LABELS[$i]:-extra-$i}"
    summarize-run --mangohud "$f" --gpu "$RAW/gpu.csv" --label "$label" --out "$OUT" || log "could not summarize $f"
    i=$((i + 1))
  done
  cp "$RAW"/config-wtf-graphics*.txt "$OUT/" 2>/dev/null || true
  log "raw: $RAW (git-ignored)   summaries: $OUT"
}

summarize_session
