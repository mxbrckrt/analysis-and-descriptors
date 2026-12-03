#!/usr/bin/env bash
# analysis-and-descriptors — macOS single launcher (Finder double-click or Terminal)
#
# Launches:
#   1. Headless SuperCollider engine (`sc/main.scd` + 16-strip `scsynth` engine)
#   2. WebSocket <-> OSC micro-bridge (`ui/bridge/ws_osc_bridge.py`)
#   3. Web UI in default browser (unless `--no-browser` or `--headless`)
#
# Automatically reads `config/machine.json` (audio device, sample rate, network ports).
# Cleanly stops all child processes on Ctrl+C or Terminal window close.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Auto-detect SuperCollider (sclang) across standard macOS install locations
if [ -z "${SCLANG:-}" ]; then
  for candidate in \
    "/Applications/SuperCollider.app/Contents/MacOS/sclang" \
    "/Applications/SuperCollider/SuperCollider.app/Contents/MacOS/sclang" \
    "/Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang" \
    "$(command -v sclang 2>/dev/null || true)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      SCLANG="$candidate"
      break
    fi
  done
fi
MACHINE_CFG="$SCRIPT_DIR/config/machine.json"

HEADLESS=0
OPEN_BROWSER=1
for arg in "$@"; do
  case "$arg" in
    --headless) HEADLESS=1; OPEN_BROWSER=0 ;;
    --no-browser) OPEN_BROWSER=0 ;;
    -h|--help)
      echo "Usage: ./launch.command [--no-browser] [--headless]"
      echo "  --no-browser  Start engine + bridge without opening the browser"
      echo "  --headless    Start only the SuperCollider engine (no bridge, no UI)"
      exit 0
      ;;
  esac
done

if [ -z "${SCLANG:-}" ] || [ ! -x "$SCLANG" ]; then
  echo "ERROR: SuperCollider (sclang) not found."
  echo "       Checked /Applications/SuperCollider.app, /Applications/SuperCollider/SuperCollider.app,"
  echo "       /Applications/supercollider/SuperCollider.app, and PATH (or set SCLANG=/path/to/sclang)."
  echo "       Install SuperCollider from https://supercollider.github.io/downloads"
  exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 not found in PATH."
  echo "       Install Xcode Command Line Tools (xcode-select --install) or Python 3 from https://www.python.org/"
  exit 1
fi

# Preflight check for FluCoMa SuperCollider extension
FLUCOMA_FOUND=0
for ext_dir in \
  "$HOME/Library/Application Support/SuperCollider/Extensions" \
  "/Library/Application Support/SuperCollider/Extensions"; do
  if [ -d "$ext_dir" ] && find "$ext_dir" -maxdepth 3 \( -iname "*FluCoMa*" -o -iname "*FluidCorpusManipulation*" -o -iname "FluidPitch*" \) 2>/dev/null | grep -q .; then
    FLUCOMA_FOUND=1
    break
  fi
done
if [ "$FLUCOMA_FOUND" -eq 0 ]; then
  echo "WARNING: FluCoMa extension was not detected in SuperCollider/Extensions."
  echo "         Download FluCoMa for SuperCollider from https://www.flucoma.org/download/"
  echo "         and copy the FluidCorpusManipulation folder into:"
  echo "         ~/Library/Application Support/SuperCollider/Extensions/"
fi

# Read web/bridge ports from config/machine.json (never stored in Cues)
read -r WEB_HOST WEB_PORT SC_UI_PORT BRIDGE_OSC_PORT < <(
  python3 - "$MACHINE_CFG" <<'PY'
import json, sys
path = sys.argv[1]
host, port, sc_port, osc_port = "127.0.0.1", 8080, 57121, 57122
try:
    with open(path) as f:
        net = json.load(f).get("network", {})
    host = net.get("webHost", host) or host
    port = int(net.get("webPort", port))
    sc_port = int(net.get("uiRecvPort", sc_port))
    osc_port = int(net.get("uiPushPort", osc_port))
except Exception:
    pass
print(host, port, sc_port, osc_port)
PY
)

BRIDGE_PID=""
SC_PID=""

cleanup() {
  trap - INT TERM EXIT
  echo ""
  echo "[launch] Stopping engine and bridge cleanly..."
  if [ -n "$BRIDGE_PID" ] && kill -0 "$BRIDGE_PID" 2>/dev/null; then
    kill -TERM "$BRIDGE_PID" 2>/dev/null || true
  fi
  if [ -n "$SC_PID" ] && kill -0 "$SC_PID" 2>/dev/null; then
    kill -TERM "$SC_PID" 2>/dev/null || true
  fi
  pkill -f "scsynth.*57110" 2>/dev/null || true
  echo "[launch] Stopped."
  exit 0
}
trap cleanup INT TERM EXIT

echo "=================================================================="
echo "  analysis-and-descriptors — 16-Strip Engine + WS<->OSC Bridge"
echo "  Dir    : $SCRIPT_DIR"
echo "  Config : config/machine.json (machine-local, outside Cues)"
echo "=================================================================="

if [ "$HEADLESS" -eq 0 ]; then
  python3 "$SCRIPT_DIR/ui/bridge/ws_osc_bridge.py" \
    --host "$WEB_HOST" \
    --port "$WEB_PORT" \
    --sc-port "$SC_UI_PORT" \
    --osc-port "$BRIDGE_OSC_PORT" &
  BRIDGE_PID=$!
fi

"$SCLANG" "$SCRIPT_DIR/sc/main.scd" &
SC_PID=$!

if [ "$OPEN_BROWSER" -eq 1 ]; then
  URL="http://127.0.0.1:${WEB_PORT}"
  (
    for _ in $(seq 1 30); do
      if curl -sf "$URL/" >/dev/null 2>&1; then
        sleep 1.2
        echo "[launch] Opening UI: $URL"
        open "$URL"
        exit 0
      fi
      sleep 0.25
    done
  ) &
fi

echo "[launch] Running. Press Ctrl+C to stop everything cleanly."
wait "$SC_PID"
