#!/usr/bin/env bash
# analysis-and-descriptors — Lanceur unique macOS (double-clic Finder ou terminal)
#
# Lance :
#   1. Le moteur SuperCollider headless (`sc/main.scd` + `scsynth` 16 canaux)
#   2. Le micro-bridge WebSocket <-> OSC (`ui/bridge/ws_osc_bridge.py`)
#   3. L'interface web dans le navigateur par défaut (sauf `--no-browser` ou `--headless`)
#
# Lit automatiquement `config/machine.json` (carte son, sample rate, ports réseau).
# Arrêt propre de tous les processus sur Ctrl+C ou fermeture de la fenêtre Terminal.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

SCLANG="/Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang"
MACHINE_CFG="$SCRIPT_DIR/config/machine.json"

HEADLESS=0
OPEN_BROWSER=1
for arg in "$@"; do
  case "$arg" in
    --headless) HEADLESS=1; OPEN_BROWSER=0 ;;
    --no-browser) OPEN_BROWSER=0 ;;
    -h|--help)
      echo "Usage: ./launch.command [--no-browser] [--headless]"
      echo "  --no-browser  Lance moteur + bridge sans ouvrir le navigateur"
      echo "  --headless    Lance uniquement le moteur SuperCollider (sans bridge ni UI)"
      exit 0
      ;;
  esac
done

if [ ! -x "$SCLANG" ]; then
  echo "ERREUR : sclang introuvable à $SCLANG"
  exit 1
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
  echo "[launch] Arrêt propre du moteur et du bridge..."
  if [ -n "$BRIDGE_PID" ] && kill -0 "$BRIDGE_PID" 2>/dev/null; then
    kill -TERM "$BRIDGE_PID" 2>/dev/null || true
  fi
  if [ -n "$SC_PID" ] && kill -0 "$SC_PID" 2>/dev/null; then
    kill -TERM "$SC_PID" 2>/dev/null || true
  fi
  pkill -f "scsynth.*57110" 2>/dev/null || true
  echo "[launch] Terminé."
  exit 0
}
trap cleanup INT TERM EXIT

echo "=================================================================="
echo "  analysis-and-descriptors — Moteur 16ch + Bridge WS<->OSC"
echo "  Dossier : $SCRIPT_DIR"
echo "  Config  : config/machine.json (hors Cues)"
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
        echo "[launch] Ouverture de l'interface : $URL"
        open "$URL"
        exit 0
      fi
      sleep 0.25
    done
  ) &
fi

echo "[launch] En cours d'exécution. Appuie sur Ctrl+C pour tout arrêter proprement."
wait "$SC_PID"
