# OSC Receiver Examples — `analysis-and-descriptors`

Ready-to-open examples to test inter-app OSC reception in seconds (zero extra packages required):

## 1. Max/MSP (`maxmsp_receiver.maxpat`)
- Uses only built-in vanilla Max objects (`udpreceive 9000`, `route`, `multislider`, `button`, `udpsend 127.0.0.1 57120`).
- Receives Loudness, Onset Triggers, Pitch, Centroid, Musical Energy, and ML Timbre Class on UDP port `9000`.
- Also includes `/cue/next` and `/cue/prev` message boxes to remotely advance Cues on port `57120`.

## 2. Pure Data Vanilla (`puredata_receiver.pd`)
- 100% **Pd Vanilla** (Pd ≥ 0.46, **zero externals**): uses built-in `[netreceive -u -b 9000]`, `[oscparse]`, `[oscformat]`, and `[netsend -u -b]`.
- Receives Loudness, Onset Bang, Pitch, Centroid, Musical Energy, and ML Timbre Class on UDP `9000`, plus a toggle to print all incoming OSC messages.
- Includes remote show-control triggers (`/cue/next`, `/cue/prev`, `/cue/go 0`, `/osc/mute`) connected automatically to `127.0.0.1:57120`.

## 3. SuperCollider (`sc_osc_receiver.scd`)
- Open in SuperCollider IDE and evaluate (`Cmd+Enter`) to monitor incoming descriptors on UDP `9000` and control Cues via `~adCtrl.sendMsg('/cue/next')`.

## 4. TouchDesigner / Resolume / D::Light Quick Tips
- **TouchDesigner**: Drop an **OSC In CHOP** (`Network Port: 9000`) — all continuous descriptors appear immediately as named channels (`video/ch1/loudness`, `ch1/meta/energy`, etc.). Set Onset routes to **Synth Gate (`1 → 0`)** for clean trigger pulses.
- **Resolume Arena**: Enable OSC Input in *Preferences → OSC* (default port `7000`), choose the **Resolume** preset when adding a destination in Step 5, and use **Synth Gate (`1 → 0`)** for clip triggers.
- **D::Light / QLab**: Send `/cue/go <idOrIdx> [fadeSec]`, `/cue/next`, `/cue/prev`, or `/cue/stop` to UDP port **`57120`** to synchronize your analysis Cuelist with your lighting/show desk.
- **Sharing your setup on stage**: Click **`📋 Copy OSC Sheet`** in Step 5 of the Web UI to copy a clean Markdown table of all active destinations and OSC addresses for your video/lighting team.
