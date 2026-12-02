# User Guide — `analysis-and-descriptors`

> **Target audience:** Sound/video/lighting operators, live performers, and technical directors — **no prior knowledge of SuperCollider or DSP is required**.

---

## 1. Philosophy: An "Analysis Console Strip"

`analysis-and-descriptors` is a **pure audio analysis** engine (it **never** routes audio to hardware outputs — **zero feedback risk**). It can listen to up to **64 physical inputs** (USB/Thunderbolt audio interface or **Dante Virtual Soundcard**) across independent **analysis strips**, and streams conditioned parameters over **OSC** to video, lighting, or audio software (**Resolume**, **TouchDesigner**, **Max/MSP**, **Millumin**, **QLab**, lighting consoles, etc.).

Each strip follows a classic mixing console signal flow from top to bottom (also shown in the collapsible interactive **Signal Flow Diagram** at the top of the workspace):

```text
1. INPUT (Physical bus 1..64 — audio interface or Dante)
       │
2. PRE-PROCESSING (Analysis Gain, High-Pass Filter, Noise Gate)
       │
3. SELECTABLE ANALYSES (each documented; plotted in the graph only when enabled)
       │
4. CONDITIONING ("Learn" p05/p95 auto-calibration + Curve & Smoothing drawer → 0.0..1.0)
       │
5. OSC OUTPUTS (Dynamic app-preset addresses + UDP anti-saturation + Live OSC Monitor)
```

---

## 2. Launching & Quitting Cleanly

- **macOS App (recommended for operators)**: run `./scripts/build_macos_app.sh` once to create `dist/Analysis & Descriptors.app`, then double-click the app — no Terminal window opens, and logs are saved to `~/Library/Logs/analysis-and-descriptors.log`.
- **Launcher script**: double-click **`launch.command`** in the project root (or run `./launch.command` in Terminal). The engine starts with an **empty Cuelist** ready to use.
- **Headless mode (no browser)**: `./launch.command --headless` runs only the SuperCollider engine.
- **Clean shutdown**: click **`⏻ Quit`** in the top-right corner → cleanly terminates `scsynth`, `sclang`, and the WebSocket bridge.
- **Language switcher**: toggle **`FR | EN`** in the top bar at any time.

---

## 3. Machine Setup (Once per Computer, Never Saved in Cues)

Click **`⚙ Audio & Network`** in the top bar. Settings are saved locally in **`config/machine.json`** and are **never stored inside Cuelist files (`cues/*.json`)**.

### A. Audio Input (Dante 16 / 32 / 64 ch & Multi-App Clock Safety)
1. **Input Audio Interface**: select your audio device (e.g. *KT-USB*, *Fireface UCX*, *Dante Virtual Soundcard*, *BlackHole 64ch*).
2. **Accessible Physical Inputs**: `16`, `32`, or **`64` inputs** (for full Dante Virtual Soundcard access). Each analysis strip freely patches any physical input `In 1..64`.
3. **Sample Rate**: keep **`Auto — follow audio interface (recommended)`**. The engine adopts macOS's active clock rate (48 kHz or **96 kHz** on `KT-USB` / `Fireface`) without conflicting with Max/MSP or Ableton Live.
4. **Zero Audio Output**: CoreAudio output clock is matched silently in the background; no audio is ever sent to speakers.

### B. Networks: Audio-over-IP (Dante) vs Data (OSC) Separation
In live shows, Dante audio traffic and OSC control data should stay strictly separated:
1. The interface table displays all macOS network adapters (`lo0`, Wi-Fi `en0`, USB/Thunderbolt Ethernet `enX`…) with their IP and subnet broadcast addresses.
2. Assign your **Reserved Audio-over-IP Interface (Dante / AES67)** — the UI warns you immediately if any OSC target accidentally points to the Dante subnet.
3. Assign your **Data Network Interface (OSC Out)**.
4. Fill targets with **127.0.0.1** (same Mac), **Data IP**, or **Data Broadcast (`.255`)** (always scoped to the Data subnet, never `255.255.255.255`), and enter the IPs/ports of your receiving machines.

---

## 4. Glossary of Pre-Processing & Analyses

### Step 2 — Pre-Processing (Before Analysis)
- **Analysis Gain (dB)**: boosts or attenuates the signal seen by analyzers without changing any audible sound.
- **High-Pass Filter — HPF (Hz)**: strips stage rumble, footsteps, and sub-bass hum before pitch or spectral extraction.
- **Noise Gate (dB)**: silences background bleed during pauses so quiet room noise does not skew pitch or centroid.

### Step 3 — Selectable Audio Analyses (Recalled Cue-by-Cue)
- **Volume / Loudness (`FluidLoudness`)**: perceived loudness in dB. Ideal for driving video opacity, dimmer intensity, or scale.
- **Envelope & Onset Detection** (3 algorithms + **Lockout / Antibis** in ms and **Probability** 0–100%):
  - **Zero-Latency Envelope & Transients**: fast asymmetric envelope follower + threshold. Ideal for drums and sharp transients.
  - **`FluidAmpSlice` (Differential)**: detects new attacks even over sustained sound.
  - **`FluidOnsetSlice` (Spectral)**: detects note or timbre changes in legato playing without an amplitude spike.
- **Pitch (`FluidPitch`)**: musical pitch (MIDI & Hz), stabilized by a median filter (rejects octave jumps) and conditional *Sample & Hold* during silence.
- **Spectral Shape & Timbre (`FluidSpectralShape` + `Novelty`)**:
  - *Centroid* (brightness: dark ↔ bright), *Spread* (bandwidth), *Flatness* (tonal ↔ noisy), *3 Rolloffs* (5%, 50%, 95%), *Crest*, and *Novelty* (sudden timbral change).
- **MFCC (13) & MelBands (16)**: multi-band timbral fingerprint (13 cepstral coefficients + 16 perceptual Mel bands). **OFF by default** to save CPU; enable for timbre classification or multi-band visuals.
- **Meta-Descriptors**: onset density (`evts/s`), normalized activity (`speed`, decaying cleanly to 0 in silence), estimated tempo (`BPM`), and trends (*crescendo / decrescendo*).

> **Indicative Graph**: ON by default in compact mode, showing **only** the curves of analyses checked on the focused strip. Click **`Graphs: ON → OFF`** in the top bar to hide it completely.

---

## 5. Conditioning, Dynamic OSC & UDP Anti-Saturation

- **Auto-Calibration (`Learn` p05 / p95)**: click **`● Learn`**, have the musician play from softest to loudest for ~5 seconds, then click **`■ Stop Learn`**. Descriptors automatically map their real dynamic range to clean `0.0 .. 1.0` outputs.
- **Curve & Smoothing Drawer (`Curve & Smoothing ▾`)**: fine-tune each descriptor's transfer curve (`lin`, `log`, `exp`, `inv`), invert output (`1 - x`), asymmetric attack/release smoothing (ms), median filter (`1/3/5/7`), and channel Pitch S&H confidence threshold.
- **Dynamic OSC Routing**: click **`+ Target Machine / App`** (presets for *Resolume*, *TouchDesigner*, *Max/MSP*, *Millumin*, *Lights/DMX*, *QLab*, *Custom*) and **`+ OSC Route`** (or **`✎`**). OSC addresses adapt automatically to the target app and remain freely editable.
- **UDP Anti-Saturation Protection**:
  1. **Per-target rate cap (`maxRateHz`)** (e.g. 30 Hz lights, 60 Hz video, 100 Hz audio).
  2. **Deadband (`send on change`)**: suppresses redundant packets when values do not move.
  3. **Priority bypass**: `onset` triggers, `snapshot` frames, and Cue *one-shots* bypass the continuous rate-limiter for minimum latency.
  4. **Live `UDP X msg/s` meter** in the top bar and per destination, plus a collapsible **`OSC Monitor ▾`** drawer (with Pause/Clear) to inspect outgoing OSC traffic in real time.

---

## 6. Cuelist (Left Column)

All Cuelist controls live in the left panel:
- **File operations**: **`📂 Load…`** (opens any `.json` in `cues/`, including the `example_show.json` demo), **`💾 Save`**, **`Save As…`**, **`🗑 Clear`**.
- **Full state capture**: **`+ New Cue`** and **`Capture State`** store active strips, enabled analyses, pre-proc/analyzer parameters, and all **OSC Gates**.
- **Organizing & Editing Cues**: use **`↑`** / **`↓`** to reorder Cues, **`⧉`** to duplicate a Cue, and **`✎`** to open the **Visual Cue Editor** (`name`, `fadeTime`, `autoFollowSec`, `autoFollowTarget`, **One-Shot OSC messages**, and **Audio-Conditional Triggers**).
- **Playback**: `◀` / `▶ GO` / `Next ▶` / `■ Stop` (with a live **fade progress bar** during transitions), keyboard shortcuts `Space` / `→` / `←`, and external OSC show control on UDP port `57120` (`/cue/go`, `/cue/next`, `/cue/prev`, `/cue/stop`, `/gate`).
