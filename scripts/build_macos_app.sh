#!/usr/bin/env bash
# analysis-and-descriptors — Build a double-clickable macOS .app launcher bundle
# Output: dist/Analysis & Descriptors.app (ignored by Git via .gitignore)
#
# End-users can double-click the .app with no Terminal window required.
# Logs are written to ~/Library/Logs/analysis-and-descriptors.log and quitting
# via the GUI `⏻ Quitter` button cleanly stops scsynth, sclang, and the bridge.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$PROJECT_DIR/dist"
APP_NAME="Analysis & Descriptors.app"
APP_DIR="$DIST_DIR/$APP_NAME"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"

echo "[build_app] Building $APP_DIR ..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# 1. Generate Info.plist (includes NSMicrophoneUsageDescription for CoreAudio inputs)
cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>ad-launcher</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.maxbruckert.analysis-and-descriptors</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Analysis &amp; Descriptors</string>
  <key>CFBundleDisplayName</key>
  <string>Analysis &amp; Descriptors</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>0.2.0</string>
  <key>LSMinimumSystemVersion</key>
  <string>12.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Analysis &amp; Descriptors requires audio input access to analyze microphones, audio interfaces, or Dante channels in real time.</string>
</dict>
</plist>
PLIST

# 2. Generate minimalist vector-like waveform AppIcon.icns using stdlib Python + sips + iconutil
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
BASE_PNG="$DIST_DIR/_icon_512.png"

python3 - "$BASE_PNG" <<'PY'
import math, struct, sys, zlib

out_path = sys.argv[1]
W = H = 512
raw = bytearray()

for y in range(H):
    raw.append(0)  # PNG filter type 0
    ny = (y / (H - 1)) * 2.0 - 1.0
    for x in range(W):
        nx = (x / (W - 1)) * 2.0 - 1.0
        # Rounded square mask
        rx = max(abs(nx) - 0.72, 0.0)
        ry = max(abs(ny) - 0.72, 0.0)
        dist = math.hypot(rx, ry)
        if dist > 0.24:
            raw.extend((0, 0, 0, 0))
            continue

        # Dark slate background with subtle radial highlight
        rad = math.hypot(nx, ny)
        r = int(12 + max(0.0, 1.0 - rad) * 14)
        g = int(18 + max(0.0, 1.0 - rad) * 24)
        b = int(32 + max(0.0, 1.0 - rad) * 34)
        a = 255

        # Subtle border ring
        if dist > 0.215:
            r, g, b = 56, 189, 248

        # Dual real-time analysis waveforms (cyan & emerald)
        if abs(nx) < 0.74:
            env = math.cos(nx * math.pi * 0.65) ** 2
            w1 = 0.38 * env * math.sin(nx * 10.5)
            w2 = 0.24 * env * math.sin(nx * 6.0 + 1.1)
            d1 = abs(ny - w1)
            d2 = abs(ny - w2)
            if d1 < 0.032:
                r, g, b = 56, 189, 248  # cyan
            elif d2 < 0.025:
                r, g, b = 52, 211, 153  # green

        # Onset marker bar
        if abs(nx - 0.22) < 0.014 and abs(ny) < 0.52:
            r, g, b = 251, 113, 133  # rose

        raw.extend((r, g, b, a))

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

ihdr = struct.pack(">IIBBBBB", W, H, 8, 6, 0, 0, 0)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
with open(out_path, "wb") as f:
    f.write(png)
PY

if command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$BASE_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null 2>&1 || true
    sz2=$((sz * 2))
    if [ "$sz2" -le 512 ]; then
      sips -z "$sz2" "$sz2" "$BASE_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1 || true
    fi
  done
  iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns" 2>/dev/null || true
fi
rm -rf "$ICONSET_DIR" "$BASE_PNG"

# 3. Create executable launcher inside Contents/MacOS/ad-launcher
cat > "$MACOS_DIR/ad-launcher" <<EOF
#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="${PROJECT_DIR}"
SCLANG="/Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang"
LOG_FILE="\$HOME/Library/Logs/analysis-and-descriptors.log"
MACHINE_CFG="\$PROJECT_DIR/config/machine.json"

mkdir -p "\$(dirname "\$LOG_FILE")"
exec >>"\$LOG_FILE" 2>&1

echo ""
echo "=================================================================="
echo "[\$(date '+%Y-%m-%d %H:%M:%S')] Launching Analysis & Descriptors.app"
echo "=================================================================="

if [ ! -d "\$PROJECT_DIR" ]; then
  osascript -e 'display alert "Analysis & Descriptors" message "Project directory not found: '"$PROJECT_DIR"'" as critical'
  exit 1
fi

if [ ! -x "\$SCLANG" ]; then
  osascript -e 'display alert "SuperCollider introuvable" message "Impossible de trouver sclang dans /Applications/supercollider/SuperCollider.app." as critical'
  exit 1
fi

cd "\$PROJECT_DIR"

read -r WEB_HOST WEB_PORT SC_UI_PORT BRIDGE_OSC_PORT < <(
  /usr/bin/python3 - "\$MACHINE_CFG" <<'PY'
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

URL="http://127.0.0.1:\${WEB_PORT}"

# If already running, just bring the Web UI to front
if curl -sf "\$URL/" >/dev/null 2>&1; then
  echo "[ad-launcher] Engine already running on \$URL — opening browser."
  open "\$URL"
  exit 0
fi

BRIDGE_PID=""
SC_PID=""

cleanup() {
  trap - INT TERM EXIT
  echo "[ad-launcher] Stopping bridge & SuperCollider..."
  if [ -n "\$BRIDGE_PID" ] && kill -0 "\$BRIDGE_PID" 2>/dev/null; then
    kill -TERM "\$BRIDGE_PID" 2>/dev/null || true
  fi
  if [ -n "\$SC_PID" ] && kill -0 "\$SC_PID" 2>/dev/null; then
    kill -TERM "\$SC_PID" 2>/dev/null || true
  fi
  pkill -f "scsynth.*57110" 2>/dev/null || true
  exit 0
}
trap cleanup INT TERM EXIT

# Prefer Homebrew/system python3
PYTHON_BIN="\$(command -v python3 || echo /usr/bin/python3)"

"\$PYTHON_BIN" "\$PROJECT_DIR/ui/bridge/ws_osc_bridge.py" \\
  --host "\$WEB_HOST" \\
  --port "\$WEB_PORT" \\
  --sc-port "\$SC_UI_PORT" \\
  --osc-port "\$BRIDGE_OSC_PORT" &
BRIDGE_PID=\$!

"\$SCLANG" "\$PROJECT_DIR/sc/main.scd" &
SC_PID=\$!

(
  for _ in \$(seq 1 40); do
    if curl -sf "\$URL/" >/dev/null 2>&1; then
      sleep 1.2
      echo "[ad-launcher] Opening \$URL"
      open "\$URL"
      exit 0
    fi
    sleep 0.25
  done
) &

wait "\$SC_PID"
EOF

chmod +x "$MACOS_DIR/ad-launcher"

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$CONTENTS_DIR/Info.plist"
fi

echo "[build_app] DONE: $APP_DIR"
echo "[build_app] Double-click '$APP_DIR' in Finder (or drag it to Applications / Dock)."
