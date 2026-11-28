# shellcheck shell=bash
# diagnose: snapshot the graphics stack this lab depends on, as JSON plus a readable summary.
#
# Read-only: it never writes outside the repository's results/ directory and never touches the
# game, the Bottles configuration or the system. Every probe that can fail degrades to null.
#
# Usage: nix run .#diagnose [-- --out DIR] [--bottle NAME] [--flavor _forever_]

set -euo pipefail

OUT_DIR="results/environment"
BOTTLE="${NRL_BOTTLE:-Battlenet}"
FLAVOR="${NRL_WOW_FLAVOR:-_forever_}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT_DIR="$2"; shift 2 ;;
    --bottle) BOTTLE="$2"; shift 2 ;;
    --flavor) FLAVOR="$2"; shift 2 ;;
    -h | --help) echo "usage: diagnose [--out DIR] [--bottle NAME] [--flavor _forever_]"; exit 0 ;;
    *) echo "diagnose: unknown argument: $1" >&2; exit 2 ;;
  esac
done

log() { printf '[diagnose] %s\n' "$*" >&2; }
# read a file or print nothing
rd() { [[ -r "$1" ]] && tr -d '\n' <"$1" || true; }
# string -> JSON string, empty -> null
js() { if [[ -n "${1:-}" ]]; then jq -Rn --arg v "$1" '$v'; else echo null; fi; }
# number -> JSON number, empty -> null
jn() { if [[ "${1:-}" =~ ^-?[0-9]+([.][0-9]+)?$ ]]; then echo "$1"; else echo null; fi; }

# ---------------------------------------------------------------- GPU discovery (first Intel xe card)
CARD=""
for c in /sys/class/drm/card[0-9]*; do
  [[ "$c" == *-* ]] && continue
  if [[ "$(rd "$c/device/vendor")" == "0x8086" ]]; then CARD="$c"; break; fi
done
[[ -n "$CARD" ]] || { log "no Intel GPU found under /sys/class/drm"; exit 1; }
DEV=$(readlink -f "$CARD/device")
PCI_ADDR=$(basename "$DEV")
log "GPU at $PCI_ADDR ($CARD)"

KDRIVER=$(basename "$(readlink -f "$DEV/driver")")

# Battlemage sits behind an internal PCIe switch; the link that matters is the first upstream
# port whose width is above x1 (the switch's internal endpoint always reads 2.5 GT/s x1).
LINK_SPEED=""; LINK_WIDTH=""; LINK_MAX_SPEED=""; LINK_MAX_WIDTH=""
p="$DEV"
while [[ "$p" == /sys/devices/pci* ]]; do
  w=$(rd "$p/current_link_width")
  if [[ -n "$w" && "$w" != "1" ]]; then
    LINK_SPEED=$(rd "$p/current_link_speed"); LINK_WIDTH="$w"
    LINK_MAX_SPEED=$(rd "$p/max_link_speed"); LINK_MAX_WIDTH=$(rd "$p/max_link_width")
    break
  fi
  p=$(dirname "$p")
done

# Largest BAR: with Resizable BAR on, it covers all of VRAM.
BAR_MAX_MIB=0
while read -r start end _; do
  s=$((start)); e=$((end))
  ((e > s)) || continue
  m=$(((e - s + 1) / 1048576))
  ((m > BAR_MAX_MIB)) && BAR_MAX_MIB=$m
done <"$DEV/resource"

# Frequencies (xe exposes them per tile/gt)
FQ="$DEV/tile0/gt0/freq0"
FREQ_JSON=$(jq -n \
  --argjson act "$(jn "$(rd "$FQ/act_freq")")" --argjson cur "$(jn "$(rd "$FQ/cur_freq")")" \
  --argjson min "$(jn "$(rd "$FQ/min_freq")")" --argjson max "$(jn "$(rd "$FQ/max_freq")")" \
  --argjson rp0 "$(jn "$(rd "$FQ/rp0_freq")")" --argjson rpn "$(jn "$(rd "$FQ/rpn_freq")")" \
  '{act_mhz:$act, cur_mhz:$cur, min_mhz:$min, max_mhz:$max, rp0_mhz:$rp0, rpn_mhz:$rpn}')

# hwmon: temperatures, power cap, energy counters
HW=$(echo "$DEV"/hwmon/hwmon* 2>/dev/null | awk '{print $1}')
HWMON_JSON="{}"
if [[ -d "$HW" ]]; then
  HWMON_JSON=$(
    for l in "$HW"/temp*_label; do
      b=${l%_label}
      printf '{"k":"temp_%s_c","v":%s}\n' "$(rd "$l")" "$(awk '{print $1/1000}' "${b}_input" 2>/dev/null || echo null)"
    done
    printf '{"k":"power_cap_w","v":%s}\n' "$(awk '{print $1/1e6}' "$HW/power1_cap" 2>/dev/null || echo null)"
    printf '{"k":"power_crit_w","v":%s}\n' "$(awk '{print $1/1e6}' "$HW/power1_crit" 2>/dev/null || echo null)"
    printf '{"k":"fan_rpm","v":%s}\n' "$(jn "$(rd "$HW/fan1_input")")"
  )
  HWMON_JSON=$(echo "$HWMON_JSON" | jq -s 'map({(.k): .v}) | add // {}')
fi

# ---------------------------------------------------------------- Vulkan
VK_SUMMARY=$(vulkaninfo --summary 2>/dev/null || true)
VK_FULL=$(vulkaninfo 2>/dev/null || true)
VK_INSTANCE=$(awk -F': ' '/Vulkan Instance Version/ {print $2; exit}' <<<"$VK_SUMMARY")
VK_DEVICE=$(awk -F'= ' '/deviceName/ && /Arc|Intel/ {print $2; exit}' <<<"$VK_SUMMARY")
VK_API=$(awk '/GPU0:/ {f=1} f && $1=="apiVersion" {print $3; exit}' <<<"$VK_SUMMARY")
VK_DRIVER_INFO=$(awk '/GPU0:/ {f=1} f && $1=="driverInfo" {sub(/^[^=]*= /,""); print; exit}' <<<"$VK_SUMMARY")
VK_DRIVER_NAME=$(awk '/GPU0:/ {f=1} f && $1=="driverName" {sub(/^[^=]*= /,""); print; exit}' <<<"$VK_SUMMARY")

INTERESTING_EXT='VK_KHR_cooperative_matrix|VK_NV_cooperative_matrix2|VK_KHR_shader_bfloat16|VK_EXT_shader_float8|VK_KHR_shader_float16_int8|VK_KHR_shader_integer_dot_product|VK_EXT_subgroup_size_control|VK_KHR_external_memory_fd|VK_EXT_external_memory_dma_buf|VK_EXT_image_drm_format_modifier|VK_KHR_timeline_semaphore|VK_KHR_ray_query|VK_KHR_acceleration_structure|VK_EXT_mesh_shader|VK_KHR_present_wait|VK_EXT_swapchain_maintenance1'
# Device extensions of the first (Arc) device only: the section before the second "Device Extensions" block.
EXT_JSON=$(awk '/^Device Extensions/ {n++} n==1' <<<"$VK_FULL" \
  | grep -oE "^\s+($INTERESTING_EXT)\s" | tr -d ' \t' | sort -u | jq -Rn '[inputs]')

HEAP0=$(awk '/memoryHeaps\[0\]/ {f=1} f && /size/ {print $3; exit}' <<<"$VK_FULL")
HEAP0_BUDGET=$(awk '/memoryHeaps\[0\]/ {f=1} f && /budget/ {print $3; exit}' <<<"$VK_FULL")

COOPMAT_JSON=$(coopmat-list 2>/dev/null | jq '[.[] | select(.device | test("Arc|Intel"))][0].configs // null' || echo null)

ICDS=$(find /run/opengl-driver/share/vulkan/icd.d/ -maxdepth 1 -name '*.json' -printf '%f\n' 2>/dev/null | sort | jq -Rn '[inputs]')
INTEL_ICD=$(jq -r '.ICD.library_path' /run/opengl-driver/share/vulkan/icd.d/intel_icd.x86_64.json 2>/dev/null || true)
MESA_STORE=$(sed -nE 's|^(/nix/store/[^/]+)/.*|\1|p' <<<"$INTEL_ICD")

# ---------------------------------------------------------------- System and session
KERNEL=$(uname -r)
NIXOS_VERSION=$(nixos-version 2>/dev/null || true)
NIXOS_REV=$(nixos-version --revision 2>/dev/null || true)
CPU=$(awk -F': ' '/model name/ {print $2; exit}' /proc/cpuinfo)
MEM_TOTAL_KB=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
MEM_AVAIL_KB=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
SWAP_TOTAL_KB=$(awk '/SwapTotal/ {print $2}' /proc/meminfo)
SWAP_FREE_KB=$(awk '/SwapFree/ {print $2}' /proc/meminfo)
HYPR_VERSION=""
if command -v hyprctl >/dev/null && [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
  HYPR_VERSION=$(hyprctl version -j 2>/dev/null | jq -r '.tag // .version // empty' || true)
fi
MONITORS="null"
if [[ -n "$HYPR_VERSION" ]]; then
  MONITORS=$(hyprctl monitors -j 2>/dev/null \
    | jq '[.[] | {name, width, height, refreshRate, scale, vrr, focused}]' || echo null)
fi

# ---------------------------------------------------------------- Bottles, Wine and WoW
BOTTLES_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/bottles"
BOTTLES_VERSION=$(bottles-cli --version 2>/dev/null | tail -1 | awk '{print $NF}' || true)
BOTTLES_PATH=$(readlink -f "$(command -v bottles-cli 2>/dev/null || echo /dev/null)")
BYML="$BOTTLES_ROOT/bottles/$BOTTLE/bottle.yml"
yml() { awk -v k="$1" '$0 ~ "^"k":" {sub("^"k": ?",""); gsub(/'"'"'/,""); print; exit}' "$BYML" 2>/dev/null || true; }
ymlp() { awk -v k="$1" '$0 ~ "^    "k":" {sub("^ +"k": ?",""); print; exit}' "$BYML" 2>/dev/null || true; }

WOW_DIR=$(readlink -f "$BOTTLES_ROOT/bottles/$BOTTLE/drive_c/Program Files (x86)/World of Warcraft" 2>/dev/null || true)
GXLOG="$WOW_DIR/$FLAVOR/Logs/gx.log"
CFG="$WOW_DIR/$FLAVOR/WTF/Config.wtf"
gx() { grep -m1 -oE "$1" "$GXLOG" 2>/dev/null || true; }
cfg() { sed -nE "s/^SET $1 \"(.*)\"\r?$/\1/p" "$CFG" 2>/dev/null | head -1; }

GX_API=""
if grep -q 'Dx12 Device Create Successful' "$GXLOG" 2>/dev/null; then GX_API="D3D12";
elif grep -q 'Dx11 Device Create Successful' "$GXLOG" 2>/dev/null; then GX_API="D3D11"; fi

WOW_JSON=$(jq -n \
  --argjson dir "$(js "$WOW_DIR")" --argjson flavor "$(js "$FLAVOR")" \
  --argjson client "$(js "$(gx 'World of Warcraft [A-Za-z]+ x86_64 [0-9.]+')")" \
  --argjson wine "$(js "$(gx 'Wine \([0-9.]+\)')")" \
  --argjson api "$(js "$GX_API")" \
  --argjson gpuinfo "$(js "$(gx 'GpuInfo: .*')")" \
  --argjson disabled "$(js "$(gx 'Disabled Settings: .*')")" \
  --argjson lowlat "$(js "$(gx 'GxLowLatencyMode: .*')")" \
  --argjson gxapi_cvar "$(js "$(cfg gxApi)")" \
  --argjson windowed "$(js "$(cfg GxWindowedResolution)")" \
  --argjson fullres "$(js "$(cfg gxFullscreenResolution)")" \
  --argjson renderscale "$(js "$(cfg renderscale)")" \
  --argjson quality "$(js "$(cfg graphicsQuality)")" \
  --argjson vsync "$(js "$(cfg vsync)")" \
  --argjson maxfps "$(js "$(cfg maxFPS)")" \
  --argjson aa "$(js "$(cfg ffxAntiAliasingMode)")" \
  --argjson resample "$(js "$(cfg ResampleQuality)")" \
  '{dir:$dir, flavor:$flavor, client_build:$client, wine_reported:$wine,
    api_from_gx_log:$api, gpu_info:$gpuinfo, disabled_settings:$disabled, low_latency:$lowlat,
    config:{gxApi:$gxapi_cvar, windowed_resolution:$windowed, fullscreen_resolution:$fullres,
            renderscale:$renderscale, graphicsQuality:$quality, vsync:$vsync, maxFPS:$maxfps,
            ffxAntiAliasingMode:$aa, ResampleQuality:$resample}}')

BOTTLE_JSON=$(jq -n \
  --argjson name "$(js "$BOTTLE")" --argjson runner "$(js "$(yml Runner)")" \
  --argjson dxvk "$(js "$(yml DXVK)")" --argjson vkd3d "$(js "$(yml VKD3D)")" \
  --argjson nvapi "$(js "$(yml NVAPI)")" --argjson windows "$(js "$(yml Windows)")" \
  --argjson sync "$(js "$(ymlp sync)")" --argjson mangohud "$(js "$(ymlp mangohud)")" \
  --argjson vkbasalt "$(js "$(ymlp vkbasalt)")" --argjson fsr "$(js "$(ymlp fsr)")" \
  --argjson gamescope "$(js "$(ymlp gamescope)")" \
  '{name:$name, runner:$runner, dxvk:$dxvk, vkd3d:$vkd3d, nvapi:$nvapi, windows:$windows,
    params:{sync:$sync, mangohud:$mangohud, vkbasalt:$vkbasalt, fsr:$fsr, gamescope:$gamescope}}')

# ---------------------------------------------------------------- Assemble
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
GIT_COMMIT=$(git rev-parse --short HEAD 2>/dev/null || true)
REPORT=$(jq -n \
  --arg ts "$TS" --argjson commit "$(js "$GIT_COMMIT")" \
  --arg kernel "$KERNEL" --argjson nixos "$(js "$NIXOS_VERSION")" --argjson nixos_rev "$(js "$NIXOS_REV")" \
  --arg cpu "$CPU" \
  --argjson mem_total "$(jn "$MEM_TOTAL_KB")" --argjson mem_avail "$(jn "$MEM_AVAIL_KB")" \
  --argjson swap_total "$(jn "$SWAP_TOTAL_KB")" --argjson swap_free "$(jn "$SWAP_FREE_KB")" \
  --argjson session "$(js "${XDG_SESSION_TYPE:-${WAYLAND_DISPLAY:+wayland}}")" \
  --argjson hypr "$(js "$HYPR_VERSION")" --argjson monitors "$MONITORS" \
  --arg pci "$PCI_ADDR" --arg kdriver "$KDRIVER" \
  --arg vid "$(rd "$DEV/vendor")" --arg did "$(rd "$DEV/device")" \
  --arg svid "$(rd "$DEV/subsystem_vendor")" --arg sdid "$(rd "$DEV/subsystem_device")" \
  --argjson link_speed "$(js "$LINK_SPEED")" --argjson link_width "$(jn "$LINK_WIDTH")" \
  --argjson link_max_speed "$(js "$LINK_MAX_SPEED")" --argjson link_max_width "$(jn "$LINK_MAX_WIDTH")" \
  --argjson bar "$BAR_MAX_MIB" --argjson freq "$FREQ_JSON" --argjson hwmon "$HWMON_JSON" \
  --argjson vk_instance "$(js "$VK_INSTANCE")" --argjson vk_device "$(js "$VK_DEVICE")" \
  --argjson vk_api "$(js "$VK_API")" --argjson vk_driver "$(js "$VK_DRIVER_NAME")" \
  --argjson vk_driver_info "$(js "$VK_DRIVER_INFO")" \
  --argjson heap0 "$(jn "$HEAP0")" --argjson heap0_budget "$(jn "$HEAP0_BUDGET")" \
  --argjson ext "$EXT_JSON" --argjson coopmat "$COOPMAT_JSON" \
  --argjson icds "$ICDS" --argjson mesa_store "$(js "$MESA_STORE")" \
  --argjson bottles_version "$(js "$BOTTLES_VERSION")" --argjson bottles_path "$(js "$BOTTLES_PATH")" \
  --argjson bottle "$BOTTLE_JSON" --argjson wow "$WOW_JSON" \
  '{timestamp:$ts, lab_commit:$commit,
    system:{kernel:$kernel, nixos:$nixos, nixos_revision:$nixos_rev, cpu:$cpu,
            mem_total_kib:$mem_total, mem_available_kib:$mem_avail,
            swap_total_kib:$swap_total, swap_free_kib:$swap_free},
    session:{type:$session, hyprland:$hypr, monitors:$monitors},
    gpu:{pci:$pci, kernel_driver:$kdriver, vendor_id:$vid, device_id:$did,
         subsystem_vendor:$svid, subsystem_device:$sdid,
         pcie:{speed:$link_speed, width:$link_width, max_speed:$link_max_speed, max_width:$link_max_width},
         largest_bar_mib:$bar, resizable_bar_full_vram:($bar >= 8192),
         freq:$freq, hwmon:$hwmon},
    vulkan:{instance_version:$vk_instance, device:$vk_device, api_version:$vk_api,
            driver:$vk_driver, driver_info:$vk_driver_info, mesa_store_path:$mesa_store,
            icds:$icds, heap0_bytes:$heap0, heap0_budget_bytes:$heap0_budget,
            extensions_of_interest:$ext, cooperative_matrix:$coopmat},
    bottles:{version:$bottles_version, package:$bottles_path, bottle:$bottle},
    wow:$wow}')

mkdir -p "$OUT_DIR"
FILE="$OUT_DIR/diagnose-$(date -u +%Y%m%dT%H%M%SZ).json"
echo "$REPORT" >"$FILE"
log "wrote $FILE"

jq -r '
  "Kernel        : \(.system.kernel)  (NixOS \(.system.nixos))",
  "GPU           : \(.vulkan.device)  [\(.gpu.kernel_driver), \(.gpu.device_id)]",
  "Driver        : \(.vulkan.driver_info)  (Vulkan \(.vulkan.api_version), loader \(.vulkan.instance_version))",
  "PCIe          : \(.gpu.pcie.speed) x\(.gpu.pcie.width)  (max \(.gpu.pcie.max_speed) x\(.gpu.pcie.max_width))",
  "ReBAR         : largest BAR \(.gpu.largest_bar_mib) MiB  -> full VRAM: \(.gpu.resizable_bar_full_vram)",
  "VRAM heap 0   : \((.vulkan.heap0_bytes // 0) / 1073741824 * 100 | floor / 100) GiB (budget now \((.vulkan.heap0_budget_bytes // 0) / 1073741824 * 100 | floor / 100) GiB)",
  "Coop matrix   : \((.vulkan.cooperative_matrix // []) | map("\(.M)x\(.N)x\(.K) \(.A)->\(.Result)") | join(", "))",
  "Power cap     : \(.gpu.hwmon.power_cap_w) W   pkg temp \(.gpu.hwmon.temp_pkg_c) C   vram \(.gpu.hwmon.temp_vram_c) C",
  "GPU freq      : act \(.gpu.freq.act_mhz) MHz  (range \(.gpu.freq.rpn_mhz)-\(.gpu.freq.rp0_mhz))",
  "Session       : \(.session.type)  Hyprland \(.session.hyprland)",
  "Bottles       : \(.bottles.version)  bottle \(.bottles.bottle.name): \(.bottles.bottle.runner), DXVK \(.bottles.bottle.dxvk), VKD3D \(.bottles.bottle.vkd3d)",
  "WoW           : \(.wow.client_build)  API \(.wow.api_from_gx_log)  (\(.wow.wine_reported))",
  "WoW gx        : \(.wow.gpu_info)  |  \(.wow.disabled_settings)"
' "$FILE"
