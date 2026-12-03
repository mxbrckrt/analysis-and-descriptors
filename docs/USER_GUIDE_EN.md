# User Guide — `analysis-and-descriptors`

> **Target audience:** Sound/video/lighting operators, live performers, and technical directors — **no prior knowledge of SuperCollider or DSP is required**.

---

## 1. Philosophy: An "Analysis Console Strip"

`analysis-and-descriptors` is a **pure audio analysis** engine (it **never** routes audio to hardware outputs — **zero feedback risk**). It provides **16 simultaneous analysis processing strips**, each freely **patchable to any physical input channel from 1 to 128** on your USB/Thunderbolt audio interface, ADAT, MADI, or **Dante Virtual Soundcard** (e.g. `18` inputs on an RME Fireface UCX, `64` inputs on DVS → `Strip 1 ← In 38`), and streams conditioned parameters over **OSC** to video, lighting, or audio software (**Resolume**, **TouchDesigner**, **Max/MSP**, **Millumin**, **QLab**, lighting consoles, etc.).

Each strip follows a classic mixing console signal flow from top to bottom (also shown in the collapsible interactive **Signal Flow Diagram** at the top of the workspace):

```text
1. INPUT (16 processing strips ← free patch across physical inputs 1..128)
       │  (or per-strip independent silent simulation player)
2. PRE-PROCESSING (Analysis Gain, High-Pass Filter, Noise Gate)
       │
3. SELECTABLE ANALYSES (1..7, each documented; plotted in the graph only when enabled)
       │
4. CONDITIONING ("Learn" p05/p95 auto-calibration + Curve & Smoothing drawer → 0.0..1.0)
       │
5. OSC OUTPUTS (Dynamic app-preset addresses + UDP anti-saturation + Live OSC Monitor)
```

---

## 2. Installation (SuperCollider + FluCoMa) & Launching

`analysis-and-descriptors` runs from a lightweight native launcher (**no heavy desktop installer, zero `npm` or `pip` packages**). Under the hood, the launcher runs **SuperCollider** headlessly (you never need to open SuperCollider IDE or write any code) and relies on the **FluCoMa** DSP extension for real-time audio descriptors.

### A. Install SuperCollider & FluCoMa (Once per Computer)

1. **SuperCollider** (`sclang` + `scsynth`) — download from **[supercollider.github.io/downloads](https://supercollider.github.io/downloads)**:
   - **macOS**: open the `.dmg` and drag `SuperCollider.app` into `/Applications/`.
   - **Windows**: run the `.exe` installer (`C:\Program Files\SuperCollider-*`).
   - **Linux**: install via your package manager (e.g. `sudo apt install supercollider`) alongside **PipeWire-JACK** or **JACK**.
2. **FluCoMa for SuperCollider** *(required — provides `FluidLoudness`, `FluidPitch`, `FluidAmpSlice`, `FluidOnsetSlice`, `FluidSpectralShape`, `FluidNoveltyFeature`, `FluidMFCC`, `FluidMelBands`)*:
   - Download **FluCoMa for SuperCollider** for your OS from **[flucoma.org/download](https://www.flucoma.org/download/)** (or [GitHub Releases](https://github.com/flucoma/flucoma-sc/releases)).
   - Unzip the archive and copy the **`FluidCorpusManipulation`** folder into SuperCollider's **`Extensions/`** folder *(create `Extensions` if it does not exist yet)*:
     - **macOS**: `~/Library/Application Support/SuperCollider/Extensions/`
     - **Windows**: `%LOCALAPPDATA%\SuperCollider\Extensions\` *(e.g. `C:\Users\<Name>\AppData\Local\SuperCollider\Extensions\`)*
     - **Linux**: `~/.local/share/SuperCollider/Extensions/`
   - *Tip*: You can also open SuperCollider once and click **File → Open user support directory** to jump directly to that folder.
   - *macOS Gatekeeper note*: If macOS blocks FluCoMa `.scx` binaries on first run, execute once in Terminal:  
     `xattr -dr com.apple.quarantine ~/Library/Application\ Support/SuperCollider/Extensions/FluidCorpusManipulation`
3. **Python 3** *(standard library only, zero `pip install`)*: pre-installed on most macOS/Linux systems; on Windows, install from [python.org/downloads](https://www.python.org/downloads/) with **"Add Python to PATH"** checked.
4. *(Optional)* **SC3-plugins** in the same `Extensions/` folder only if you want the `Tartini` pitch tracker (`SC Pitch` and `FluidPitch` work out of the box without it).

### B. Launching & Quitting Cleanly

- **OS Launchers** (each automatically checks for SuperCollider & FluCoMa, starts with an **empty Cuelist** ready to use, and opens the Web UI):
  - **macOS**: double-click **`launch.command`** in Finder (or run `./launch.command` in Terminal).
  - **Windows**: double-click **`launch.bat`** in File Explorer (or run `launch.bat` in Command Prompt / PowerShell).
  - **Linux**: run **`./launch.sh`** (`chmod +x launch.sh` on first use if needed).
- **CLI options** (all 3 platforms): `--no-browser` (engine + bridge without opening a browser tab) or `--headless` (SuperCollider engine only, controlled over OSC/MIDI).
- **Clean shutdown**: click **`⏻ Quit`** in the top-right corner (or press `Ctrl+C` in the launcher window) → cleanly terminates `scsynth`, `sclang`, and the WebSocket bridge.
- **Language & Layout**: toggle **`FR | EN`**, hide/show **`Graphs`** or **`Diagram`**, and collapse Steps `1`–`5` (`▾ / ▸`) at any time.

---

## 3. Machine Setup (Once per Computer, Never Saved in Cues)

Click **`⚙ Audio & Network`** in the top bar. Settings are saved locally in **`config/machine.json`** and are **never stored inside Cuelist files (`cues/*.json`)**.

### A. Audio Input (16 Analysis Strips ← up to 128 Physical Inputs)
1. **Input Audio Interface**: select your audio device (e.g. *KT-USB*, *Fireface UCX*, *Dante Virtual Soundcard*, *BlackHole 64ch*).
2. **Accessible Physical Inputs**: `16`, **`18` (RME Fireface UCX)**, `24`, `32`, `48`, **`64` (Dante Virtual Soundcard 64)**, or **`128` (MADI / Dante 128)**.
   - **Key distinction**: the engine processes up to **16 simultaneous analysis strips** (Strips 1–16), while **each strip can freely patch any physical input** from your audio interface (e.g. `Strip 1 ← In 38`, `Strip 2 ← In 51`) — and that input patch can even change Cue-by-Cue!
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

### Step 3 — Selectable Audio Analyses (1 to 6, Recalled Cue-by-Cue)
- **1. Volume / Loudness (`FluidLoudness`)**: perceived loudness in dB. Ideal for driving video opacity, dimmer intensity, or scale. Adjust Attack/Release smoothing and DSP rate in `⚙`.
- **2. Envelope & Onsets** — provides **both** a continuous envelope follower (`0..1`) and an immediate onset trigger, with **3 selectable algorithms** + **Lockout / Antibis** (ms) and **Probability** (0–100%):
  - **Zero-Latency Envelope & Transients**: fastest follower (tune **Env. Attack**, **Env. Decay**, Sensitivity, Threshold, and Hysteresis). Ideal for drums and sharp hits.
  - **`FluidAmpSlice` (Differential)**: compares fast vs slow envelopes — detects new attacks **even over sustained sound**.
  - **`FluidOnsetSlice` (Spectral)**: detects note or timbre changes **without a volume spike** (*legato* playing, strings, voice).
- **3. Pitch (`FluidPitch`)**: musical pitch (MIDI & Hz), stabilized by a median filter (rejects octave jumps) and conditional *Sample & Hold* during silence. Inside `⚙`: choose algorithm (*YinFFT* recommended, *Harmonic Product*, *Cepstrum*) and Min/Max frequency range.
- **4. Spectral Shape & Timbre (`FluidSpectralShape` + `Novelty`)** — describes sound "color":
  - ***Centroid*** (brightness): dark/low ↔ bright/high (in MIDI).
  - ***Spread*** (bandwidth): pure sine tone ↔ rich chord or broad noise.
  - ***Flatness*** (tonal vs noisy): very negative dB = pure tone; near `0 dB` = white noise / breath / cymbal.
  - ***Rolloff 5% / 50% / 95%***: MIDI frequencies containing 5%, 50%, and 95% of spectral energy.
  - ***Crest***: prominence of the dominant spectral peak vs average energy.
  - ***Novelty***: detects sudden timbral shifts using the algorithm chosen in `⚙` (*Spectrum*, *MFCC*, *Chroma/Harmony*, *Pitch*, or *Loudness*).
- **5. MFCC (13) & MelBands (16)** — **in plain English**:
  - **16 MelBands**: think of a **16-band graphic EQ** from bass to treble shaped like human hearing. Sent over OSC as a 16-float list — ideal for driving 16 lights, visual bars, or shader bands!
  - **13 MFCCs**: a **timbre / vowel fingerprint** (telling an "Ah" from an "Ee", or warm vs metallic texture) *independently of pitch and volume*. **`c1..c13`** (default) excludes overall loudness for pure timbre; **`c0..c12`** includes overall energy in `c0`. **OFF by default** (saves CPU); when enabled, a dedicated bar spectrum appears automatically in the graph.
- **6. Musical & Ensemble Meta-Descriptors (zero external dependencies)**: translate sound into **6 high-level musical families** (shown live right on Card 6 and ready for OSC routing & Cue Audio Triggers):
  1. **Global Musical Energy (`musicalEnergy`, *Arousal*)**: 1 composite `0.0 – 1.0` intensity fader combining Loudness (40%) + Onset Speed (25%) + Brightness (20%) + Timbre Flux (15%) — from *calm/dark* to *climax*.
  2. **Phrasing & Silence (`phraseActive`, `phraseDuration`, `silenceDuration`, `dutyCycle`)**: tracks playing (`1`) vs rest (`0`, tuned via *Phrase Threshold* dB and *Phrase Hold* s), live duration in seconds, and staccato ↔ legato ratio. Ideal to auto-trigger a Cue after 3 s of silence!
  3. **Rhythm & Groove (`rhythmicRegularity`, `speed`, `onsetDensity`, `tempoBpm`)**: rhythmic steadiness (`1.0` = steady pulse/groove · `0.0` = free/rubato), smoothed speed, and estimated tempo.
  4. **Melodic Gesture (`melodicContour`, `pitchRange`, `pitchStability`)**: ascending (`> 0.5` ↗) vs descending (`< 0.5` ↘) phrase, recent melodic span (semitones), and straight tone (`1.0`) vs vibrato/glissando.
  5. **Color & Texture (`tonality`, `timbreFlux`)**: pure pitched tone (`1.0`) vs breath/noise (`0.0`), plus rate of timbral mutation.
  6. **Multi-Strip Ensemble (`ensembleVoices`, `ensembleEnergy`, `ensembleDensity`)**: how many active strips are playing together (*Solo ↔ Tutti*) and collective group energy.
- **7. Timbre / Playing-Technique Classifier (ML — optional, OFF by default)**: real-time *Small-Data ML* classifier (weighted k-NN on 13 MFCC + 4 Spectral features, **0 external dependencies**) recognizing **2 to 6 playing techniques or textures** (e.g. *Arco / Pizz / Sul Ponticello / Noise*) in a 30-second soundcheck:
  1. Check Card 7 (auto-enables MFCC & Spectral), name your classes, and click **`● Rec`** for 3–5 s on each sound (silence is ignored automatically).
  2. Click **`⚡ Train`** (< 10 ms): the winning class, confidence, and **continuous per-class probabilities** appear live, route via **`+ OSC Route → 8. Timbre Classifier (ML)`** (`mlClass`, `mlConf`, `mlProbs`, `mlProb0..5`) or Cue **Audio Triggers**, and **persist directly inside your Cuelist (`.json`)**.

### Understanding the 3 OSC Send Modes (inside `+ OSC Route`)
1. **Continuous (`rt`)**: streams values continuously (rate-limited + deadband) — great for faders, positions, opacity.
2. **Snapshot**: *"takes a photo"* of pitch or timbre at the exact moment of each onset (after `Snapshot Delay`, default 15 ms) and **holds that value steady** until the next hit — ideal for changing color or layout only on new notes!
3. **Onset Trigger (`onset`)** — 3 selectable behaviors depending on the receiving app:
   - **Single Bang (`1`)**: emits a single `1` per hit *(ideal for Max/MSP, QLab, Millumin, sequencers)*.
   - **Synth Trigger / Gate (`1 → 0`)**: sends `1` then automatically returns `0` after `pulseMs` ms *(ideal for Resolume flash, TouchDesigner CHOPs, DMX-OSC)*.
   - **Toggle (`0 ↔ 1`)**: flips ON/OFF on every hit.

> **`OSC Gate open` & Multi-Strip Offline Simulation (16 Independent Players)**: OSC packets are only emitted while the strip and selected analysis module are ON (if unchecked, an amber `⏸ Analysis OFF` badge shows the route is paused). To rehearse without an audio interface or microphone, **every one of the 16 strips has its own independent silent simulation player**: drop `.wav`/`.aiff` files into **`audio_samples/`**, click `↻` in Step 1, and run different files in parallel across strips (e.g. `cello_pizz.wav` on Strip 1 + `hihat_figure.wav` on Strip 2 simultaneously). Each simulated strip tab displays an amber badge (`🎵 filename`) and remembers its own selection when switching strips.

---

## 5. Conditioning, Dynamic OSC & No-Autoscroll OSC Monitor

- **Auto-Calibration (`Learn` p05 / p95 — statistical calibration, not Machine Learning)**: click **`● Learn`**, play from softest to loudest for ~3–5 seconds, then click **`■ Stop Learn`**. Learned Min/Max bounds are **persisted inside the Cuelist (`.json`)**, **manually editable** (`Min / Max Bound`) in **`Curve & Smoothing ▾`**, and **stored + interpolated per Cue**!
- **Curve & Smoothing Drawer (`Curve & Smoothing ▾`)**: fine-tune `inMin / inMax` bounds, curve (`lin`, `log`, `exp`, `inv`), invert (`1 - x`), asymmetric attack/release smoothing (ms), median filter (`1/3/5/7`), and Pitch S&H threshold.
- **Dynamic OSC Routing**: click **`+ Target Machine / App`** and **`+ OSC Route`**. Parameter groups match analyses `1..6` in exact order and auto-format semantic addresses (e.g. `/ch1/mfcc`, `/max/ch1/pitch/midi`).
- **UDP Anti-Saturation & No-Autoscroll Monitor**: per-target `maxRateHz` + deadband + priority bypass for onsets/snapshots/one-shots. Open **`OSC Monitor ▾`** in either **Page (12 lines · auto-clear)** or **Live Values (1 row / address)** mode, with **`⚡ Ping Test`** and Pause/Clear.

---

## 6. D::Light-Style Sequential Cuelist & `Edit` / `Show` Modes

The left panel displays a **4-Cue auto-scrolling viewport**; the **live indicative graph** (toggleable via `Graphs: ON/OFF`) sits **between Steps 2 and 3 in Edit mode** and moves **right above the Cuelist in Show mode**:
- **High-contrast color coding**: **ACTIVE = Blue** (top banner under graph) + **Light Blue** (active row in list) · **NEXT = Yellow** (queued next — clicking any Cue sets it as Next yellow).
- **D::Light-style sequential transport**:
  - **`▶ GO`** (`Space`): fades into the **Next (yellow)** Cue using its `fadeTime` (or the `Fade` override).
  - **`◀ GO-BACK`** (`Shift+Space`): **reverse-fades** back to the previous Cue using the active Cue's `fadeTime`.
  - **`⏮ Step -`** (`←`) / **`Step + ⏭`** (`→`): instant jump with **0s fade**.
  - **`■ Stop`** (`Esc`): stops active fades, auto-follow timers, and audio triggers.
- **`✎ Edit` | `🎬 Show` modes** (top bar): **Show mode** hides all editing panels, expands the sequential Cuelist + graph + read-only input meters, and locks destructive edit controls (`🗑`, `✕`, `✎`, `↑`/`↓`).
- **File & Cue management**: **`📂 Load…`**, **`💾 Save`**, **`Save As…`**, **`🗑 Clear`**, **`+ New Cue`**, **`Capture State`**, **`↑`/`↓`**, **`⧉`** (duplicate), **`✎`** (Visual Cue Editor), and external OSC show control on UDP port `57120`.
