# shellcheck shell=bash
# recording-notify: desktop feedback for MangoHud recordings during a baseline session.
#
# MangoHud's Shift_L+F2 toggles logging with no visible cue when its HUD is hidden, and a
# double press silently ends a recording. This watches the session's log folder from outside
# the game and sends a desktop notification when a recording starts, finishes, or is discarded
# as too short, naming the scenario it will be counted as. One line per event also goes to
# stdout. It exits when the game does.
#
#   recording-notify RAW_SESSION_DIR [--scenarios a,b,c] [--min-seconds 30]

set -euo pipefail

RAW="${1:?usage: recording-notify RAW_SESSION_DIR [--scenarios a,b,c] [--min-seconds 30]}"
shift
SCENARIOS="city,forest,water,night,dungeon,crowd,pan"
MIN_S=30
while [[ $# -gt 0 ]]; do
  case "$1" in
    --scenarios) SCENARIOS="$2"; shift 2 ;;
    --min-seconds) MIN_S="$2"; shift 2 ;;
    *) echo "recording-notify: unknown argument: $1" >&2; exit 2 ;;
  esac
done
IFS=, read -r -a LABELS <<<"$SCENARIOS"
DIR="$RAW/mangohud"

notify() {
  echo "$1: $2"
  notify-send -a "neural-rendering-lab" -t 6000 "$1" "$2" 2>/dev/null || true
}
seconds() { awk -F, 'NR > 3 && $2 > 0 && $2 < 60000 { t += $2 } END { printf "%d", t / 1000 }' "$1"; }
avg_fps() {
  awk -F, 'NR > 3 && $2 > 0 && $2 < 60000 { t += $2; n++ } END { if (t > 0) printf "%.0f", 1000 * n / t; else print "?" }' "$1"
}

declare -A size changed state
valid=0
# Recordings made before the watch started are already final: count them, do not announce them.
while IFS= read -r f; do
  state[$f]=old
  if (( $(seconds "$f") >= MIN_S )); then valid=$((valid + 1)); fi
done < <(find "$DIR" -maxdepth 1 -name '*.csv' ! -name '*_summary.csv' 2>/dev/null | sort)
notify "Baseline watch" "next recording counts as ${LABELS[$valid]:-extra} ($((valid + 1))/${#LABELS[@]}). Press Shift_L+F2 ONCE and wait."

while pgrep -f 'Wow\.exe' >/dev/null; do
  now=$(date +%s)
  while IFS= read -r f; do
    [[ "${state[$f]:-}" == old || "${state[$f]:-}" == "done" ]] && continue
    sz=$(stat -c %s "$f")
    if [[ -z "${state[$f]:-}" ]]; then
      state[$f]=active; size[$f]=$sz; changed[$f]=$now
      notify "Recording ${LABELS[$valid]:-extra} ($((valid + 1))/${#LABELS[@]})" "started: play the route, it stops by itself"
      continue
    fi
    if [[ "$sz" != "${size[$f]}" ]]; then
      size[$f]=$sz; changed[$f]=$now
    elif (( now - changed[$f] >= 4 )); then
      state[$f]="done"
      secs=$(seconds "$f")
      if (( secs >= MIN_S )); then
        notify "Recorded ${LABELS[$valid]:-extra}" "${secs} s, about $(avg_fps "$f") fps. Next: ${LABELS[$((valid + 1))]:-none, quit the game}"
        valid=$((valid + 1))
      else
        notify "Discarded (${secs} s)" "too short, it was stopped by a second press. Redo ${LABELS[$valid]:-extra}: press ONCE and wait."
      fi
    fi
  done < <(find "$DIR" -maxdepth 1 -name '*.csv' ! -name '*_summary.csv' 2>/dev/null | sort)
  sleep 1
done
echo "game closed: ${valid} scenario(s) recorded"
