# Musical Recipes & Live Use Cases — `analysis-and-descriptors`

> **Goal:** Get reliable musical results fast during rehearsals and shows. This concise guide summarizes the **6 one-click Instrument Profiles** (available in Step 1 of every strip) and practical **recipes** for driving visuals, lighting, and synthesis over OSC.

---

## The 30-Second Rule of Thumb (Before Every Run-Through)

1. **Apply an Instrument Profile** in Step 1 (`Instrument Profile (Preset)`) → pre-configures HPF/LPF, Gate, enabled analyses, Onset/Pitch algorithms, phrasing thresholds, and starter ML classes.
2. **Calibrate to the room & performer**: have the musician play 4–5 seconds from *pp* to *ff* and click **`● Learn`** (Step 4) → auto-calibrates `0.0 – 1.0` (`p05 / p95` quantiles).
3. **Store** into a Cue (`+ New Cue` or `Capture Full State`).

> Presets are never locked black boxes: every parameter remains freely editable, and applying a preset never touches OSC routes or already-trained ML datasets.

---

## Overview of the 6 Instrument Profiles

| Profile | HPF / Gate | Enabled Analyses | Onset & Pitch | Go-To OSC Descriptors |
|---|---|---|---|---|
| **🎤 Voice** | HPF 85 Hz · LPF OFF · Gate -62 dB | Loud · Onset · Pitch · Spec · Meta | `FluidOnsetSlice` (80 ms) · `SC Pitch` (75–1200 Hz) | `tonality`, `mlProb0..2`, `pitchMidi`, `phraseActive` |
| **🎻 Bowed Strings** | HPF 50 Hz · Gate -68 dB | Loud · Onset · Pitch · Spec · Meta | `FluidOnsetSlice` (120 ms) · `YinFFT` (55–2500 Hz) | `musicalEnergy`, `centroid`, `pitchMidi`, `mlClass` |
| **🥁 Percussion / Drums** | HPF 35 Hz · Gate -60 dB | Loud · Onset · Spec · Meta *(Pitch OFF)* | `Zero-Latency` (**45 ms**) | `onset` (`pulse 1→0`), `onsetDensity`, `tempoBpm`, `centroid` |
| **🎷 Winds / Brass** | HPF 70 Hz · Gate -64 dB | Loud · Onset · Pitch · Spec · Meta | `FluidAmpSlice` (110 ms) · `YinFFT` (70–2200 Hz) | `loudnessDb`, `centroid`, `melodicContour`, `phraseDuration` |
| **🎹 Piano / Polyphonic** | HPF 35 Hz · Gate -68 dB | Loud · Onset · Spec · Meta *(Pitch OFF)* | `FluidAmpSlice` (65 ms) | `musicalEnergy`, `onset`, `centroid`, `silenceDuration` |
| **🎛️ Electronic / Full Mix** | HPF 28 Hz · Gate -78 dB | Loud · Onset · Spec · Meta *(Pitch OFF)* | `FluidOnsetSlice` (75 ms) | `musicalEnergy`, `rhythmicRegularity`, `timbreFlux`, `novelty` |

---

## Recipe 1 — Voice: Separating Vowels & Consonants over OSC

### Option A — Instant, Zero Training (`tonality` + `onset`)
- Apply the **🎤 Voice** profile.
- Route **`tonality`** continuously (`rt`):
  - **Vowels** (voiced, harmonic) → `tonality` near **`1.0`**.
  - **Unvoiced consonants** (`s, sh, f, p, t, k`) → `tonality` near **`0.0`** (with high `flatness`).
- Route **`onset`** with `pulse` behavior (`1 → 0`, 50 ms) to trigger on plosive attacks.
- *Acoustic note:* voiced consonants (`m, n, v, z, l`) still vibrate the vocal cords, so `tonality` stays mid-high — use Option B when you need clean separation.

### Option B — High Precision: **Card 7 (ML Classifier on 13 MFCC + 4 Spectral)**
1. Apply the **🎤 Voice** profile → Card 7 already has 3 vocal starter classes (`Voyelles`, `Fricatives (s,ch,f)`, `Plosives (p,t,k)` — rename freely) with fast smoothing (`smoothFrames = 2`).
2. Enable **Card 7 (ML)**, record 3–5 seconds of each class on the live voice, and click **`⚡ Train`**.
3. Route over OSC:
   - **`mlProb0`** → *Vowels* continuous probability (`0.0 – 1.0`, e.g. smooth video shader opacity)
   - **`mlProb1`** → *Fricatives* continuous probability (`0.0 – 1.0`, e.g. particles / grain / bright FX)
   - **`mlProb2`** → *Plosives* (or **`mlClass`** for discrete switching)
4. **Avoid these pitfalls:** keep **`LPF` OFF** (or > 10 kHz — sibilants `s / sh / f` live in 4–10 kHz), and set `minLoudDb` just above stage noise.

---

## Recipe 2 — Bowed Strings & Soloists: Phrasing, Energy & Playing Techniques

- **Expressive lighting / video tracking**: apply **🎻 Bowed Strings**, then route **`musicalEnergy`** (smooth loudness + brightness + density blend) and **`phraseActive`** (`1` while playing, `0` during rests).
- **Legato bow changes**: `FluidOnsetSlice` (spectral flux) catches bow changes and note articulation even without amplitude drops.
- **Live playing techniques**: enable **Card 7 (ML)** (seeded with `Arco / Pizz / Sul Pont / Bruit`), record ~4 s per technique, and keep **`minConf` around 55–65%** to prevent jittery flips.
- **Clean held pitch**: enable **Sample & Hold** in Step 4 (`pitchMidi`) so the last confident pitch holds steady across pauses.

---

## Recipe 3 — Percussion & Drums: Clean Transients Without Double Triggers

- Apply **🥁 Percussion / Drums** (`Pitch` stays OFF to save CPU, `antibisMs` is set to `45 ms`).
- **Choosing the right Onset algorithm:**
  - `Zero-Latency` *(profile default)*: tightest latency for snare, toms, woodblock, hand percussion.
  - `FluidAmpSlice`: handles resonant kick/toms cleanly without re-triggering on decay tails.
  - `FluidOnsetSlice`: great for cymbals or drum overheads (detects timbral shifts).
- **Eliminating double triggers:** raise **`antibisMs`** (`60–120 ms`) if one hit fires twice; lower it (`25–40 ms`) for fast rolls.
- **Drum vs. Cymbal without ML:** route **`centroid`** in **`Snapshot` (on onset)** mode → each hit sends one clean number (`low` = kick/skin, `high` = cymbal/rimshot).
- **Into Resolume / D::Light / Max:** use **`Pulse 1 → 0`** (50 ms) onset behavior for clean button/flash triggers.

---

## Recipe 4 — Winds, Brass & Piano / Polyphonic Sources

- **🎷 Winds / Brass**: pair **`loudnessDb`** (`log` curve to tame *ff* peaks) + **`centroid`** (timbral brightness tracks air pressure closely) + **`melodicContour`** (`< 0.5` falling phrase, `> 0.5` rising phrase).
- **🎹 Piano / Harp / Guitar**: keeps **`Pitch` OFF** by default (chords confuse monophonic pitch trackers) and uses **`FluidAmpSlice`** to detect new hammer/pluck attacks cleanly even over sustained pedal beds. Re-enable `Pitch` only on strictly monophonic passages.

---

## Recipe 5 — Electronic Buses & Multi-Instrument Ensembles (Dante)

- **Electronic / full-mix bus**: apply **🎛️ Electronic / Full Mix** → **`musicalEnergy`**, **`rhythmicRegularity`** (rises when a steady beat locks in), and **`timbreFlux`** (tracks filter sweeps and sonic transitions).
- **4–16 musicians over Dante**:
  1. Enable only the strips you need and patch physical inputs straight from the top rack (`In ▾`).
  2. Route **Ensemble meta-descriptors** from any active strip: **`ensembleVoices`** (count of musicians playing simultaneously), **`ensembleEnergy`** (combined stage energy), and **`ensembleDensity`** (combined rhythmic activity).
  3. Structure your show with **Cues**: activate *Voice* in Scene 1, fade over `2.0 s` into *Percussion + Strings* in Scene 2, and leave unused strips bypassed.
  4. During soundcheck, toggle **`🔇 Mute OSC`** (top bar) to tweak strips safely without sending stray packets to lighting or video desks.
