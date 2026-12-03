# Analysis & Descriptors

**Real-Time 16-Strip Audio Analysis, Musical Meta-Descriptors, Small-Data ML Timbre Classifier, Sequential Cuelist & Inter-App OSC Bridge.**

Built on **SuperCollider (`scsynth` + `sclang`) + FluCoMa** with a strictly decoupled, zero-dependency **HTML / CSS / JS + Canvas** web interface communicating over a lightweight Python 3 **WebSocket ↔ OSC** micro-bridge.

> **Pure audio analysis — zero audio output (zero feedback risk on stage).**  
> **100% open-source, self-contained, zero npm/pip packages required.**

---

## Why This Tool?

`analysis-and-descriptors` turns live microphones, acoustic instruments, DAW buses, or Dante/MADI feeds into **clean, perceptually calibrated (`0.0 – 1.0`) control streams and stage Cues** ready to drive any creative or show-control software — locally or over a LAN:

- **Visuals / Scenography**: TouchDesigner, Resolume, MadMapper, Millumin
- **Audio / Synthesis**: Max/MSP, Pure Data, Ableton Live, Reaper, SuperCollider
- **Lighting & Show Control**: D::Light, QLab, Chataigne, DMX-OSC consoles
- **Real-Time 3D**: Unreal Engine, Unity

---

## Key Features

- **16 Simultaneous Analysis Strips ← up to 128 Physical Inputs**:
  - Process up to **16 independent analysis strips** in parallel (with per-strip and per-block DSP bypass to save CPU).
  - Open up to **128 physical hardware inputs** in *Audio & Network* (`16`, `18` Fireface UCX, `24`, `32`, `48`, `64` Dante Virtual Soundcard, `128` MADI/Dante) and freely patch any physical input to any strip (e.g. `Strip 1 ← In 38`) — even Cue-by-Cue.
- **7 Modular Real-Time Analysis Families** (selectable & recalled per Cue):
  1. **Volume / Loudness** (`FluidLoudness` in dB + True Peak + derivative)
  2. **Envelope & Onsets** — 3 selectable algorithms (Zero-Latency Envelope/Transients, `FluidAmpSlice`, `FluidOnsetSlice`) + shared `antibis` lockout (ms) & Bernoulli probability
  3. **Pitch** — `FluidPitch` (YinFFT / HPS / Cepstrum, 2048-sample window) + native SuperCollider `Pitch.kr` (autocorrelation + 7-frame median + clarity) + auto-detected `Tartini` if SC3-plugins is installed
  4. **Spectral Shape & Novelty** — Centroid, Spread, Skewness, Kurtosis, Rolloff 5%/50%/95%, Flatness (dB), Crest (dB) & `FluidNoveltyFeature`
  5. **13 MFCCs & 16 MelBands** (OFF by default, dedicated live bar spectrum when enabled)
  6. **High-Level Musical & Ensemble Meta-Descriptors** (pure `sclang`) — `musicalEnergy` (*Arousal*), phrasing & silence (`phraseActive`, `phraseDuration`, `silenceDuration`, `dutyCycle`), groove (`rhythmicRegularity`, `speed`, `tempoBpm`), melodic gesture (`melodicContour`, `pitchRange`, `pitchStability`), color (`tonality`, `timbreFlux`), and multi-strip ensemble (`ensembleVoices`, `ensembleEnergy`, `ensembleDensity`)
  7. **Optional Small-Data ML Timbre / Playing-Technique Classifier** (OFF by default, pure `sclang`, zero extra dependencies) — recognize 2 to 6 live playing techniques (e.g. *Arco / Pizz / Sul Ponticello / Noise*) in 30 seconds on 13 MFCC + 4 Spectral features, outputting winning class (`mlClass`), confidence (`mlConf`), and continuous per-class probabilities (`mlProbs`, `mlProb0..5`), persisted directly inside the Cuelist `.json`
- **Statistical `Learn` Conditioning (`p05 / p95`)**:
  - 3–5 second quantile auto-calibration per descriptor (editable `inMin / inMax`, curves `lin/log/exp/inv`, inversion, median filter, asymmetric attack/release smoothing, conditional Pitch Sample & Hold), persisted inside the Cuelist and interpolated per Cue.
- **D::Light-Style Sequential Cuelist & `Edit / Show` Modes**:
  - Captures, recalls, and smoothly interpolates Steps 1–5 over `fadeTime` (`GO`, reverse-fade `GO-BACK`, instant `Step -/+`, `Stop`, `Auto-Follow`, `One-Shot` OSC messages, `Audio-Conditional Triggers`, external OSC `/cue/*` & MIDI triggers).
  - **`Show` mode** locks out accidental edits and displays a 4-Cue auto-scrolling viewport with live oscilloscope above.
- **Universal OSC Router with UDP Anti-Saturation**:
  - Dedicated **OSC Destinations** (app presets, per-target `maxRateHz` rate-limiter, `deadband` send-on-change) and **OSC Messages & Routing** (instant 0 ms **OSC Gates**, Continuous / Onset-Snapshot / Bang / Synth Gate `1→0` / Toggle modes, live non-scrolling **OSC Monitor**).
  - Strict AoIP (Dante) vs. Data (OSC) network interface separation in machine-local `config/machine.json` (never leaked into Cuelists).
- **16-Strip Offline Parallel Simulation**:
  - Every strip has its own independent silent audio file player (`audio_samples/*.wav/.aiff`) or synthetic generator, runnable simultaneously in parallel to prepare multi-instrument shows and Cues without an audio interface.
- **Stage Safety & Show Control**:
  - **Global `🔇 Mute OSC` kill-switch** in the top bar (instantly suspends all outgoing UDP without modifying Gates or Cues).
  - **Unsaved (`●`) indicators** on active Cue & project file, plus a prominent **Simulation Active warning banner** with 1-click **`■ Stop All Tests`** so you never walk on stage still playing a test file.
  - **MIDI Learn & External OSC**: 1-click **`🎹 MIDI Learn`** (`Note On`, `CC ≥ 64`, `Program Change`) inside the Cue Editor + live external OSC/MIDI activity pill (port `57120`).
  - **1-Click `📋 Copy OSC Sheet`**: copies a clean Markdown routing table of all active destinations & OSC addresses to share with video/lighting teams.
  - **Band-Pass Pre-Processing (`HPF + LPF`)** to isolate target frequency bands against stage bleed, and **ML `minConf` confidence hysteresis** to prevent jittery class flips.
- **Multi-OS Launchers & Ready-to-Open Examples**:
  - Preflight SuperCollider + FluCoMa checks in [`launch.command`](launch.command) (macOS), plus [`launch.sh`](launch.sh) (Linux) and [`launch.bat`](launch.bat) (Windows).
  - Zero-dependency receiver examples in [`examples/`](examples/README.md) (vanilla **Max/MSP**, **Pure Data Vanilla**, and **SuperCollider** + TouchDesigner/Resolume/D::Light tips).

---

## Architecture Overview

```text
Physical Inputs (1..128: Audio Interface / Dante / MADI)
   or 16 Independent Silent Simulation Players (audio_samples/)
                       │
                       ▼
┌─────────────────────────────────────────────────────────────┐
│  SuperCollider Engine (`sc/` — runs 100% headless)          │
│  1. scsynth (16 strips): Pre-proc → FluCoMa + SC UGens      │
│  2. sclang : Learn Conditioning, Meta-Descriptors & ML      │
│  3. sclang : Sequential Cuelist, Fade Interpolator & Router │
└──────────────────────┬──────────────────────────┬───────────┘
                       │ External OSC (UDP)       │ Internal OSC (57121/57122)
                       ▼                          ▼
     Resolume / TouchDesigner / Max /     Python 3 Micro-Bridge
     D::Light / QLab / Unreal / DAWs      (`ui/bridge/ws_osc_bridge.py`)
                                                  │ HTTP + WebSocket (8080)
                                                  ▼
                                          Decoupled Web UI (`ui/web/`)
                                          (Local browser or LAN tablet)
```

---

## Requirements

- **macOS, Linux, or Windows** (`launch.command` on macOS, `launch.sh` on Linux, `launch.bat` on Windows)
- **[SuperCollider](https://supercollider.github.io/)** (`sclang` + `scsynth`)
- **[FluCoMa for SuperCollider](https://www.flucoma.org/)** installed in your SuperCollider `Extensions/` folder
- **Python 3** (standard library only — **zero `pip install` needed**)
- *(Optional)* **SC3-plugins** if you want the `Tartini` pitch algorithm (`SC Pitch` and `FluidPitch` work out of the box without it)

---

## Quick Start

1. **Clone the repository**:
   ```bash
   git clone <your-repo-url>
   cd analysis-and-descriptors
   ```
2. **Launch engine + WebSocket bridge + browser UI**:
   ```bash
   ./launch.command
   ```
   *(Or double-click `launch.command` in Finder.)*
   - `--no-browser` — start engine + bridge without opening a browser tab
   - `--headless` — start only the SuperCollider engine (controlled via external OSC on port `57120` / MIDI)
3. **Configure your audio interface & network (once per computer)**:
   - Click **`⚙ Audio & Network`** in the top bar (saved locally to `config/machine.json`, ignored by Git — see [`config/machine.example.json`](config/machine.example.json)).
4. **Try immediately without a microphone**:
   - Drop any `.wav` or `.aiff` files into [`audio_samples/`](audio_samples/README.txt), click `↻` in Step 1, and pick a file (you can play different files on multiple strips simultaneously!), or click **`📂 Load…`** to explore [`cues/example_show.json`](cues/example_show.json).
5. **Quit cleanly**:
   - Click **`⏻ Quit`** in the top-right corner of the Web UI, or press `Ctrl+C` in Terminal.

---

## Project Structure

```text
analysis-and-descriptors/
├── launch.command                  # Single launcher (SC engine + WS/OSC bridge + browser)
├── sc/
│   ├── main.scd                    # Headless SuperCollider entry point
│   ├── synthdefs/
│   │   └── ad_synthdefs.scd        # Modular per-strip DSP SynthDefs (FluCoMa + SC)
│   ├── engine/
│   │   ├── dsp_manager.scd         # 16-strip manager, 1..128 hwBus patch, 16 test players
│   │   ├── conditioning.scd        # Perceptive units, Learn p05/p95, curves, S&H, smoothing
│   │   ├── meta_descriptors.scd    # Musical & ensemble meta-descriptors v2 + pipeline
│   │   ├── ml_classifier.scd       # Small-data 17-D k-NN timbre/technique classifier
│   │   ├── osc_router.scd          # Multi-target OSC router, gates, rate-limit, deadband
│   │   ├── cuelist.scd             # Sequential Cuelist, fades, audio/MIDI/OSC triggers
│   │   ├── machine_config.scd      # Machine-local audio/network config (outside Cues)
│   │   ├── ui_server.scd           # Internal OSC UI server & compact UDP snapshots
│   │   └── json_io.scd             # Strict typed RFC 8259 JSON parser & serializer
│   └── tests/                      # Standalone SuperCollider DSP/Cuelist/FluCoMa tests
├── ui/
│   ├── bridge/
│   │   ├── ws_osc_bridge.py        # Zero-dependency Python 3 HTTP + WebSocket <-> OSC bridge
│   │   └── test_bridge_e2e.py      # Full isolated live E2E test suite (53 checks)
│   └── web/
│       ├── index.html              # Console-strip Web UI layout & modals
│       ├── styles.css              # Multi-theme responsive styling
│       ├── app.js                  # Reactive UI client, 60 fps Canvas scope & MFCC/Mel view
│       └── i18n.js                 # Complete FR / EN translations & instant help tooltips
├── config/
│   └── machine.example.json        # Machine-local config template (config/machine.json is gitignored)
├── cues/
│   └── example_show.json           # Sample 4-Cue show (schemaVersion: 1)
├── audio_samples/
│   └── README.txt                  # Drop local .wav/.aiff files here for offline simulation
└── docs/
    ├── USER_GUIDE_EN.md            # Complete operator guide (English)
    ├── USER_GUIDE.md               # Guide utilisateur complet (Français)
    ├── osc-protocol.md             # Internal Engine <-> Bridge <-> UI OSC specification
    └── cuelist-schema.md           # Cuelist JSON v1 schema specification
```

---

## Documentation

- **Operator Guides**: [User Guide (English)](docs/USER_GUIDE_EN.md) · [Guide Utilisateur (Français)](docs/USER_GUIDE.md)
- **Technical Specs**: [Architecture](ARCHITECTURE.md) · [Internal OSC Protocol](docs/osc-protocol.md) · [Cuelist JSON Schema](docs/cuelist-schema.md) · [Changelog](CHANGELOG.md)

---

## Automated Verification

Run the isolated end-to-end suite (boots a separate `scsynth` + `sclang` + bridge on isolated ports `57310/57320–57322/18080`, safe alongside a live session):

```bash
python3 ui/bridge/test_bridge_e2e.py
```

---

## Branching Workflow

- **`main`**: stable, tested releases.
- **`dev`**: active development branch (merged into `main` on verified milestones).

---

## Credits & License

- **Author**: Max Bruckert
- **Built with**: [SuperCollider](https://supercollider.github.io/) & [FluCoMa](https://www.flucoma.org/)
- **Inspired by**: [Data Knot](https://rodrigo-constanzo.com/data-knot/) (Rodrigo Constanzo / FluCoMa — perceptive dB/MIDI units, dual RT/Snapshot modes, meta-descriptors) and D::Light sequential show control
- **License**: [MIT](LICENSE)
