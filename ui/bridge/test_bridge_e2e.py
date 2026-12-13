#!/usr/bin/env python3
"""
Step 5 end-to-end verification:
  sclang sc/main.scd (scsynth 16ch + ui_server UDP 57121 -> 57122)
    <-> ui/bridge/ws_osc_bridge.py (HTTP/WS :18080)
    <-> Real HTTP + RFC 6455 WebSocket client
"""

import asyncio
import base64
import json
import os
import signal
import struct
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SCLANG = "/Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang"
BRIDGE = ROOT / "ui" / "bridge" / "ws_osc_bridge.py"
HTTP_PORT = 18080
SC_SYNTH_PORT = 57310
SC_CTRL_PORT = 57320
SC_UI_RECV_PORT = 57321
BRIDGE_OSC_PORT = 57322


def ws_pack_client_text(text: str) -> bytes:
    """RFC 6455 masked client text frame."""
    payload = text.encode("utf-8")
    mask = b"\x12\x34\x56\x78"
    n = len(payload)
    hdr = bytearray([0x81])
    if n < 126:
        hdr.append(0x80 | n)
    elif n < 65536:
        hdr.append(0x80 | 126)
        hdr.extend(struct.pack("!H", n))
    else:
        hdr.append(0x80 | 127)
        hdr.extend(struct.pack("!Q", n))
    hdr.extend(mask)
    masked = bytes(payload[i] ^ mask[i & 3] for i in range(n))
    return bytes(hdr) + masked


async def ws_read_server_frame(reader: asyncio.StreamReader):
    hdr = await reader.readexactly(2)
    opcode = hdr[0] & 0x0F
    length = hdr[1] & 0x7F
    if length == 126:
        length = struct.unpack("!H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", await reader.readexactly(8))[0]
    payload = await reader.readexactly(length) if length > 0 else b""
    return opcode, payload


async def run_e2e():
    failures = []

    def check(cond: bool, label: str):
        if cond:
            print(f"  [PASS] {label}", flush=True)
        else:
            print(f"  [FAIL] {label}", flush=True)
            failures.append(label)

    # 1. Start bridge on isolated ports (never collides with a live running session!)
    bridge_proc = subprocess.Popen(
        [
            sys.executable, str(BRIDGE),
            "--host", "127.0.0.1",
            "--port", str(HTTP_PORT),
            "--sc-port", str(SC_UI_RECV_PORT),
            "--osc-port", str(BRIDGE_OSC_PORT),
        ],
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    # 2. Start headless SuperCollider engine on isolated server & UDP ports
    sc_boot_wrapper = Path("/tmp/ad_e2e_isolated_main.scd")
    sc_boot_wrapper.write_text(
        f"(\n"
        f"~adConfig = IdentityDictionary[\n"
        f"  \\server -> Server(\\ad_e2e, NetAddr(\"127.0.0.1\", {SC_SYNTH_PORT})),\n"
        f"  \\oscControlPort -> {SC_CTRL_PORT},\n"
        f"  \\uiRecvPort -> {SC_UI_RECV_PORT},\n"
        f"  \\uiPushPort -> {BRIDGE_OSC_PORT}\n"
        f"];\n"
        f"\"{ROOT / 'sc' / 'main.scd'}\".load;\n"
        f")\n"
    )
    sc_proc = subprocess.Popen(
        [SCLANG, str(sc_boot_wrapper)],
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )

    try:
        # Wait for both bridge and sclang engine to boot
        await asyncio.sleep(3.5)

        # 3. Verify static HTTP serving of ui/web/ + read-only /docs & /sc source links
        for path, marker in [
            ("/", "block-diagram-svg"),
            ("/styles.css", "--accent"),
            ("/i18n.js", "AD_I18N"),
            ("/app.js", "requestAnimationFrame"),
            ("/docs/USER_GUIDE.md", "Tranche de Console"),
            ("/docs/USER_GUIDE_EN.md", "Analysis Console Strip"),
            ("/docs/MUSICAL_RECIPES.md", "Recette 1"),
            ("/docs/MUSICAL_RECIPES_EN.md", "Recipe 1"),
            ("/sc/main.scd", "adLoadSynthDefs"),
            ("/cues/example_show.json", "cue_1_intro"),
        ]:
            with urllib.request.urlopen(f"http://127.0.0.1:{HTTP_PORT}{path}", timeout=3) as resp:
                body = resp.read().decode("utf-8", errors="replace")
                check(resp.status == 200 and marker in body, f"HTTP GET {path} -> 200 OK")

        # 4. Connect real WebSocket client to /ws
        reader, writer = await asyncio.open_connection("127.0.0.1", HTTP_PORT)
        ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
        req = (
            f"GET /ws HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{HTTP_PORT}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {ws_key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        )
        writer.write(req.encode("ascii"))
        await writer.drain()
        hs = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=3.0)
        check(b"101 Switching Protocols" in hs, "WebSocket handshake 101 Switching Protocols")

        received = {
            "snapshots": [],
            "machine_infos": [],
            "cuelist_files": [],
            "cue_details": {},
            "cond_states": [],
            "fade_events": [],
            "mfcc_frames": [],
            "meta_frames": [],
            "ml_states": [],
            "ml_frames": [],
            "test_files": [],
            "udp_telem": [],
            "overview_count": 0,
            "overview_frames": [],
            "hw_levels_frames": [],
            "focus_samples": [],
            "onsets": 0,
            "osc_logs": [],
            "notifies": [],
            "goodbyes": [],
        }

        async def pump(duration: float):
            end = asyncio.get_running_loop().time() + duration
            while True:
                rem = end - asyncio.get_running_loop().time()
                if rem <= 0:
                    break
                try:
                    op, payload = await asyncio.wait_for(ws_read_server_frame(reader), timeout=min(rem, 0.2))
                    if op == 0x1:
                        msg = json.loads(payload.decode("utf-8"))
                        addr = msg.get("address")
                        args = msg.get("args", [])
                        if addr == "/ui/state/snapshot" and args:
                            received["snapshots"].append(json.loads(args[0]))
                        elif addr == "/ui/machine/info" and args:
                            received["machine_infos"].append(json.loads(args[0]))
                        elif addr == "/ui/cuelist/files" and args:
                            received["cuelist_files"].append(json.loads(args[0]))
                        elif addr == "/ui/cue/detail" and len(args) >= 2:
                            received["cue_details"][int(args[0])] = json.loads(args[1])
                        elif addr == "/ui/test/files" and args:
                            received["test_files"].append(json.loads(args[0]))
                        elif addr == "/ui/telem/mfcc" and args:
                            received["mfcc_frames"].append(args)
                        elif addr == "/ui/telem/meta" and args:
                            received["meta_frames"].append(args)
                        elif addr == "/ui/ml/state" and len(args) >= 2:
                            received["ml_states"].append(json.loads(args[1]))
                        elif addr == "/ui/telem/ml" and args:
                            received["ml_frames"].append(args)
                        elif addr == "/ui/cond/state" and len(args) >= 2:
                            received["cond_states"].append(json.loads(args[1]))
                        elif addr == "/ui/telem/fade" and len(args) >= 2:
                            received["fade_events"].append((args[0], args[1]))
                        elif addr == "/ui/telem/udp" and args:
                            received["udp_telem"].append(args)
                        elif addr == "/ui/system/goodbye":
                            received["goodbyes"].append(args)
                        elif addr == "/ui/telem/overview":
                            received["overview_count"] += 1
                            received["last_overview_len"] = len(args)
                            received["overview_frames"].append(args)
                        elif addr == "/ui/telem/hw_levels":
                            received["hw_levels_frames"].append(args)
                        elif addr == "/ui/telem/focus":
                            received["focus_samples"].append(args)
                        elif addr == "/ui/telem/onset":
                            received["onsets"] += 1
                        elif addr == "/ui/osc/log":
                            received["osc_logs"].append(args)
                        elif addr == "/ui/notify":
                            received["notifies"].append(args)
                except asyncio.TimeoutError:
                    pass

        def send_cmd(address, args):
            writer.write(ws_pack_client_text(json.dumps({"address": address, "args": args})))

        # Wait for initial empty-startup sync snapshot, file list & telemetry
        # (retry /ui/cmd/sync cleanly if scsynth needed an extra moment for audio fallback)
        for _ in range(5):
            await pump(0.8)
            if received["snapshots"] and received["cuelist_files"]:
                break
            send_cmd("/ui/cmd/sync", [])
            await writer.drain()
        check(len(received["snapshots"]) >= 1, f"Received initial /ui/state/snapshot (n={len(received['snapshots'])})")
        snap0 = received["snapshots"][-1] if received["snapshots"] else {}
        check(len(snap0.get("channels", [])) == 16 and len(snap0.get("cues", [])) == 0,
              f"Clean empty startup: 16 strips & 0 cues (ch={len(snap0.get('channels', []))}, cues={len(snap0.get('cues', []))})")
        files0 = received["cuelist_files"][-1] if received["cuelist_files"] else []
        check("example_show.json" in files0, f"Cuelist browser listed example_show.json ({files0})")

        # Load example_show.json dynamically via /ui/cmd/cuelist/load
        send_cmd("/ui/cmd/cuelist/load", ["example_show.json"])
        await writer.drain()
        await pump(0.35)
        snap_loaded = received["snapshots"][-1]
        check(len(snap_loaded.get("cues", [])) == 4 and snap_loaded.get("currentCueId") == "cue_1_intro",
              f"Loaded example_show.json -> 4 cues, active cue_1_intro (got {snap_loaded.get('currentCueId')})")
        check(received["overview_count"] >= 5 and received.get("last_overview_len") == 49,
              f"16-ch overview telemetry streaming (frames={received['overview_count']}, args={received.get('last_overview_len')})")
        check(len(received["hw_levels_frames"]) >= 5 and len(received["hw_levels_frames"][-1]) >= 16,
              f"Raw hardware input metering /ui/telem/hw_levels streaming (frames={len(received['hw_levels_frames'])}, ch={len(received['hw_levels_frames'][-1]) if received['hw_levels_frames'] else 0})")
        check(len(received["udp_telem"]) >= 1, f"Live UDP throughput /ui/telem/udp streaming (n={len(received['udp_telem'])})")

        # 5. Start internal synthetic test source on Ch 1 via WS -> sclang
        send_cmd("/ui/cmd/test/source", [1, 1, 0, 440.0, 3.0])
        await writer.drain()
        await pump(1.1)

        pitches = [s[4] for s in received["focus_samples"] if len(s) >= 7 and s[6] > 0.6]
        med_pitch = sorted(pitches)[len(pitches) // 2] if pitches else -1
        check(received["onsets"] >= 2, f"Live /ui/telem/onset flashes received over WS (n={received['onsets']})")
        check(abs(med_pitch - 69.0) < 1.5, f"Live /ui/telem/focus pitch near 69 MIDI for 440Hz (got {med_pitch:.2f})")
        check(len(received["osc_logs"]) >= 1, f"Outgoing external OSC monitor /ui/osc/log streaming (n={len(received['osc_logs'])})")

        # 6. Trigger Cue Next via WS -> verify snapshot updates to cue_2_active & fade telemetry streams
        received["fade_events"].clear()
        send_cmd("/ui/cmd/cue/next", [-1.0])
        await writer.drain()
        await pump(0.35)
        snap1 = received["snapshots"][-1]
        check(snap1.get("currentCueId") == "cue_2_active",
              f"/ui/cmd/cue/next switched active cue to cue_2_active (got {snap1.get('currentCueId')})")
        check(len(received["fade_events"]) >= 2,
              f"Live /ui/telem/fade progress streamed during Cue transition (n={len(received['fade_events'])})")

        # 6b. Per-descriptor Conditioning, Meta-Descriptors & Envelope/FluCoMa DSP params
        send_cmd("/ui/cmd/cue/stop", [])  # Finish/stop cue_2_active's 1.5s fade before manual conditioning edits
        await writer.drain()
        await asyncio.sleep(0.05)
        send_cmd("/ui/cmd/cond/set", [1, "loudnessDb", json.dumps({"curve": "exp", "smoothReleaseMs": 180.0, "invert": True})])
        send_cmd("/ui/cmd/cond/set", [1, "_channel", json.dumps({"pitchConfThresh": 0.75})])
        send_cmd("/ui/cmd/meta/set", [1, json.dumps({
            "densityWindowSec": 3.5, "slewMs": 750.0, "ctrlWindowSize": 25,
            "phraseThreshDb": -50.0, "phraseHoldSec": 0.8
        })])
        send_cmd("/ui/cmd/dsp/param", [1, "slideAttackMs", 12.5])
        send_cmd("/ui/cmd/dsp/param", [1, "slideDecayMs", 240.0])
        send_cmd("/ui/cmd/dsp/param", [1, "ampOnThresh", 8.5])
        send_cmd("/ui/cmd/dsp/param", [1, "pitchAlgo", 1])
        await writer.drain()
        await pump(0.35)
        cs = received["cond_states"][-1] if received["cond_states"] else {}
        ld_cfg = cs.get("descriptors", {}).get("loudnessDb", {})
        mc_cfg = cs.get("metaCfg", {})
        check(
            ld_cfg.get("curve") == "exp" and abs(ld_cfg.get("smoothReleaseMs", 0) - 180.0) < 0.1
            and ld_cfg.get("invert") is True and abs(cs.get("pitchConfThresh", 0) - 0.75) < 0.01,
            f"/ui/cmd/cond/set updated curve/release/invert/pitchConfThresh ({ld_cfg.get('curve')}, {ld_cfg.get('smoothReleaseMs')}, pConf={cs.get('pitchConfThresh')})"
        )
        check(
            abs(mc_cfg.get("densityWindowSec", 0) - 3.5) < 0.05 and abs(mc_cfg.get("slewMs", 0) - 750.0) < 1.0
            and mc_cfg.get("ctrlWindowSize") == 25 and abs(mc_cfg.get("phraseThreshDb", 0) - (-50.0)) < 0.5,
            f"/ui/cmd/meta/set updated meta-descriptor windows, slew & phrasing ({mc_cfg})"
        )
        meta_ok = any(len(m) >= 16 and float(m[1]) > 0.01 and int(m[2]) == 1 and int(m[12]) >= 1 for m in received["meta_frames"])
        check(meta_ok, f"Live /ui/telem/meta (musicalEnergy, phraseActive, ensemble) streamed (n={len(received['meta_frames'])})")

        # Route musicalEnergy over OSC and verify live emission
        received["osc_logs"].clear()
        send_cmd("/ui/cmd/route/upsert", [json.dumps({
            "id": "ch1_meta_energy", "ch": 1, "source": "musicalEnergy", "mode": "rt",
            "target": "video", "address": "/ch1/meta/energy", "outMin": 0.0, "outMax": 1.0, "gate": True
        })])
        await writer.drain()
        await pump(0.45)
        has_energy_osc = any(len(l) >= 2 and l[1] == "/ch1/meta/energy" for l in received["osc_logs"])
        check(has_energy_osc, f"Dynamic OSC route for musicalEnergy streamed /ch1/meta/energy (logs={len(received['osc_logs'])})")

        # 6c. Live OSC Ping Test -> guarantees immediate /ui/osc/log event
        received["osc_logs"].clear()
        send_cmd("/ui/cmd/osc/ping", ["video"])
        await writer.drain()
        await pump(0.3)
        has_ping_log = any(len(l) >= 2 and l[1] == "/ad/ping" for l in received["osc_logs"])
        check(has_ping_log, f"/ui/cmd/osc/ping emitted /ad/ping into /ui/osc/log (n={len(received['osc_logs'])})")

        # 6d. Detach & Reconnect WebSocket client (simulating closing & reopening browser tab)
        writer.close()
        await asyncio.sleep(0.4)
        reader, writer = await asyncio.open_connection("127.0.0.1", HTTP_PORT)
        ws_key2 = base64.b64encode(os.urandom(16)).decode("ascii")
        writer.write((
            f"GET /ws HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{HTTP_PORT}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {ws_key2}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        ).encode("ascii"))
        await writer.drain()
        hs2 = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=3.0)
        received["snapshots"].clear()
        await pump(0.45)
        snap_reconn = received["snapshots"][-1] if received["snapshots"] else {}
        ch1_rec = next((c for c in snap_reconn.get("channels", []) if c["ch"] == 1), {})
        p_rec = ch1_rec.get("params", {})
        check(
            b"101 Switching Protocols" in hs2
            and snap_reconn.get("currentCueId") == "cue_2_active"
            and abs(p_rec.get("slideAttackMs", 0) - 12.5) < 0.1
            and abs(p_rec.get("slideDecayMs", 0) - 240.0) < 0.1,
            f"Closing & reopening UI preserved engine state uninterrupted (cue={snap_reconn.get('currentCueId')}, att={p_rec.get('slideAttackMs')}, dec={p_rec.get('slideDecayMs')})"
        )

        # 7. Toggle OSC Gate, physical hwBus patch, and Analysis toggle via WS
        send_cmd("/ui/cmd/gate", ["ch1_loud_video", 0])
        send_cmd("/ui/cmd/channel/hwbus", [1, 12])
        send_cmd("/ui/cmd/channel/analysis", [1, "pitch", 0])
        await writer.drain()
        await pump(0.3)
        snap2 = received["snapshots"][-1]
        loud_route = next((r for r in snap2.get("routes", []) if r["id"] == "ch1_loud_video"), None)
        ch1 = next((c for c in snap2.get("channels", []) if c["ch"] == 1), None)
        check(loud_route is not None and loud_route["gate"] is False,
              "/ui/cmd/gate closed ch1_loud_video instantaneously")
        check(ch1 is not None and ch1.get("hwBus") == 12,
              f"/ui/cmd/channel/hwbus patched Strip 1 to physical input 12 (got {ch1.get('hwBus') if ch1 else None})")
        send_cmd("/ui/cmd/channels/patch_1to16", [])
        await writer.drain()
        await pump(0.25)
        snap2b = received["snapshots"][-1]
        ch1_reset = next((c for c in snap2b.get("channels", []) if c["ch"] == 1), None)
        check(ch1_reset is not None and ch1_reset.get("hwBus") == 1,
              f"/ui/cmd/channels/patch_1to16 restored 1:1 patch (got Strip 1 <- In {ch1_reset.get('hwBus') if ch1_reset else None})")
        check(ch1 is not None and ch1["blocks"]["pitch"] is False and ch1["analyses"]["pitch"] is False,
              "/ui/cmd/channel/analysis disabled pitch analysis & bypassed heavy DSP block")

        # 8. Test Learn start & stop via WS
        send_cmd("/ui/cmd/learn/start", [1])
        await writer.drain()
        await pump(0.5)
        send_cmd("/ui/cmd/learn/stop", [1, 1])
        await writer.drain()
        await pump(0.3)
        learn_notes = [n[1] for n in received["notifies"] if len(n) >= 2 and "Learn stopped" in n[1]]
        check(len(learn_notes) >= 1, f"Learn start/stop completed via WS ({learn_notes[-1] if learn_notes else 'none'})")

        # 9. Test machine hardware/network scan + live OSC target override (strictly separate from Cues!)
        cfg_file = ROOT / "config" / "machine.json"
        had_cfg_file = cfg_file.exists()
        orig_cfg_bytes = cfg_file.read_bytes() if had_cfg_file else None
        tmp_cue_file = Path("/tmp/ad_e2e_cue_check.json")
        try:
            send_cmd("/ui/cmd/machine/scan", [])
            await writer.drain()
            await pump(0.4)
            check(len(received["machine_infos"]) >= 1, "Received /ui/machine/info hardware & network report")
            minfo = received["machine_infos"][-1] if received["machine_infos"] else {}
            check(len(minfo.get("inDevices", [])) >= 1 and len(minfo.get("networkInterfaces", [])) >= 1,
                  f"Scanned CoreAudio inputs ({len(minfo.get('inDevices', []))}) & network interfaces ({len(minfo.get('networkInterfaces', []))})")

            net_patch = {
                "oscInterface": "lo0",
                "oscControlPort": SC_CTRL_PORT,
                "webHost": "127.0.0.1",
                "broadcastEnabled": False,
                "targetOverrides": {
                    "video": {"host": "127.0.0.1", "port": 9123},
                    "audio": {"host": "127.0.0.1", "port": 8000},
                    "lights": {"host": "127.0.0.1", "port": 7000},
                },
            }
            send_cmd("/ui/cmd/machine/apply_network", [json.dumps(net_patch)])
            await writer.drain()
            await pump(0.35)
            snap3 = received["snapshots"][-1]
            vid_t = next((t for t in snap3.get("targets", []) if t["id"] == "video"), None)
            check(vid_t is not None and vid_t["port"] == 9123,
                  f"Machine network override applied live to video target (port={vid_t['port'] if vid_t else None})")

            # Save cuelist to temp file and verify machine override did NOT leak into Cue JSON!
            send_cmd("/ui/cmd/cuelist/save", [str(tmp_cue_file)])
            await writer.drain()
            await pump(0.3)
            saved_cue = json.loads(tmp_cue_file.read_text())
            saved_vid = next((t for t in saved_cue.get("targets", []) if t["id"] == "video"), None)
            check(saved_vid is not None and saved_vid["port"] == 9000 and "audio" not in saved_cue and "network" not in saved_cue,
                  "Saved Cuelist JSON kept base port 9000 and contains zero machine audio/network settings")
            saved_cal = saved_cue.get("channels", {}).get("1", {}).get("calibration", {})
            check("loudnessDb" in saved_cal and "inMin" in saved_cal["loudnessDb"],
                  "Saved Cuelist JSON persisted Step 4 Learn calibration (channels.1.calibration)")
        finally:
            if had_cfg_file and orig_cfg_bytes is not None:
                cfg_file.write_bytes(orig_cfg_bytes)
            elif not had_cfg_file and cfg_file.exists():
                cfg_file.unlink()
            if tmp_cue_file.exists():
                tmp_cue_file.unlink()

        # 10. Dynamic OSC target + route upsert (including onset pulse 1->0), MFCC live telemetry & audio file test player
        send_cmd("/ui/cmd/target/upsert", [json.dumps({
            "id": "resolume", "appPreset": "resolume", "host": "127.0.0.1", "port": 7001, "maxRateHz": 60, "enabled": True
        })])
        send_cmd("/ui/cmd/route/upsert", [json.dumps({
            "id": "ch1_res_op", "ch": 1, "source": "loudnessDb", "mode": "rt",
            "target": "resolume", "address": "/composition/layers/1/video/opacity/values", "gate": True
        })])
        send_cmd("/ui/cmd/route/upsert", [json.dumps({
            "id": "ch1_res_onset", "ch": 1, "source": "onset", "mode": "onset",
            "target": "resolume", "address": "/composition/layers/1/clips/1/connect",
            "gate": True, "onsetBehavior": "pulse", "pulseMs": 40
        })])
        send_cmd("/ui/cmd/channel/analysis", [1, "mfccMel", 1])
        send_cmd("/ui/cmd/dsp/param", [1, "slideAttackMs", 5.0])
        send_cmd("/ui/cmd/dsp/param", [1, "slideDecayMs", 40.0])
        send_cmd("/ui/cmd/dsp/param", [1, "pitchAlgo", 2])
        send_cmd("/ui/cmd/dsp/param", [1, "mfccMinFreq", 80.0])
        send_cmd("/ui/cmd/cue/add", [json.dumps({"id": "cue_5_live", "name": "5. Live Test", "fadeTime": 0.5})])
        received["osc_logs"].clear()
        received["mfcc_frames"].clear()
        await writer.drain()
        await pump(0.9)
        snap4 = received["snapshots"][-1]
        has_res_target = any(t["id"] == "resolume" and t.get("appPreset") == "resolume" for t in snap4.get("targets", []))
        has_res_route = any(r["id"] == "ch1_res_op" and r["address"] == "/composition/layers/1/video/opacity/values" for r in snap4.get("routes", []))
        check(has_res_target and has_res_route, "Dynamic Resolume target & route created live via WS")
        check(len(snap4.get("cues", [])) == 5 and snap4.get("currentCueId") == "cue_5_live",
              f"Dynamic Cue created & activated (cues={len(snap4.get('cues', []))}, active={snap4.get('currentCueId')})")
        onset_vals = {l[3] for l in received["osc_logs"] if len(l) >= 4 and l[1] == "/composition/layers/1/clips/1/connect"}
        check("1" in onset_vals and "0" in onset_vals, f"Onset pulse behavior (1 -> 0) streamed over OSC ({onset_vals})")
        check(len(received["mfcc_frames"]) >= 2 and len(received["mfcc_frames"][-1]) == 30,
              f"Live /ui/telem/mfcc (13 MFCC + 16 MelBands) streamed when enabled (n={len(received['mfcc_frames'])})")

        # 10a-file. Audio File Player test source (generate tiny 440 Hz mono WAV in /tmp and play silently)
        import math, wave
        tmp_wav = Path("/tmp/ad_e2e_440.wav")
        try:
            with wave.open(str(tmp_wav), "wb") as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(48000)
                frames = bytearray()
                for n in range(24000):
                    s = int(16000 * math.sin(2.0 * math.pi * 440.0 * n / 48000.0))
                    frames.extend(struct.pack("<h", s))
                wf.writeframes(bytes(frames))
            send_cmd("/ui/cmd/channel/analysis", [1, "pitch", 1])
            send_cmd("/ui/cmd/test/file", [1, 1, str(tmp_wav)])
            received["focus_samples"].clear()
            await writer.drain()
            await pump(0.8)
            f_pitches = [s[4] for s in received["focus_samples"] if len(s) >= 7 and s[6] > 0.6]
            f_med = sorted(f_pitches)[len(f_pitches) // 2] if f_pitches else -1
            check(abs(f_med - 69.0) < 1.5, f"Silent WAV file test player analyzed 440 Hz -> ~69 MIDI (got {f_med:.2f})")

            # Verify native SC Pitch.kr (pitchAlgo = 3) tracks 440 Hz accurately too
            send_cmd("/ui/cmd/dsp/param", [1, "pitchAlgo", 3])
            received["focus_samples"].clear()
            await writer.drain()
            await pump(0.8)
            sc_pitches = [s[4] for s in received["focus_samples"] if len(s) >= 7 and s[6] > 0.5]
            sc_med = sorted(sc_pitches)[len(sc_pitches) // 2] if sc_pitches else -1
            check(abs(sc_med - 69.0) < 1.5, f"Native SC Pitch.kr (algo=3) tracked 440 Hz -> ~69 MIDI (got {sc_med:.2f})")

            # Verify relative audio_samples/ discovery (/ui/test/files) & relative playback
            sample_files = [p.name for p in sorted((ROOT / "audio_samples").glob("*.wav"))]
            if sample_files:
                send_cmd("/ui/cmd/test/files", [])
                await writer.drain()
                await pump(0.3)
                listed = received["test_files"][-1] if received["test_files"] else []
                check(sample_files[0] in listed, f"/ui/test/files listed relative audio_samples/ ({len(listed)} files)")
                send_cmd("/ui/cmd/test/file", [1, 1, sample_files[0]])
                received["focus_samples"].clear()
                await writer.drain()
                await pump(0.7)
                max_rms = max((s[1] for s in received["focus_samples"] if len(s) >= 2), default=-144.0)
                check(max_rms > -60.0, f"Relative audio_samples/{sample_files[0]} played silently into DSP (peak {max_rms:.1f} dB)")

            send_cmd("/ui/cmd/dsp/param", [1, "pitchAlgo", 2])
            send_cmd("/ui/cmd/test/file", [1, 0, ""])
            await writer.drain()
            await pump(0.2)
        finally:
            if tmp_wav.exists():
                tmp_wav.unlink()

        # 10a. Visual Cue Editor (/ui/cmd/cue/edit), Duplicate (/ui/cmd/cue/duplicate) & Move (/ui/cmd/cue/move)
        send_cmd("/ui/cmd/cue/edit", [4, json.dumps({
            "name": "5. Edited Climax",
            "fadeTime": 2.5,
            "autoFollowSec": 8.0,
            "oneShots": [{"target": "resolume", "address": "/scene/go", "args": [5, "go"]}],
            "audioTriggers": [{"id": "at1", "ch": 1, "metric": "speed", "op": ">", "threshold": 0.7, "holdSec": 0.4, "targetCue": "cue_1_intro", "cooldownSec": 2.0, "oneShot": True}]
        })])
        await writer.drain()
        await pump(0.3)
        snap4e = received["snapshots"][-1]
        c4 = snap4e["cues"][4]
        check(
            c4.get("name") == "5. Edited Climax" and abs(c4.get("fadeTime", 0) - 2.5) < 0.01
            and len(c4.get("oneShots", [])) == 1 and len(c4.get("audioTriggers", [])) == 1,
            f"/ui/cmd/cue/edit updated metadata, oneShots & audioTriggers ({c4.get('name')})"
        )

        send_cmd("/ui/cmd/cue/duplicate", [4])
        await writer.drain()
        await pump(0.25)
        send_cmd("/ui/cmd/cue/move", [5, 0])
        await writer.drain()
        await pump(0.25)
        snap4m = received["snapshots"][-1]
        check(
            len(snap4m.get("cues", [])) == 6 and "(copy)" in snap4m["cues"][0].get("name", ""),
            f"/ui/cmd/cue/duplicate + /ui/cmd/cue/move worked (n={len(snap4m.get('cues', []))}, first={snap4m['cues'][0].get('name')})"
        )

        # 10a-fullrecall: Capture Cue A vs Cue B across ALL 5 steps & verify recall + fade sync!
        send_cmd("/ui/cmd/channel/hwbus", [1, 3])
        send_cmd("/ui/cmd/channel/analysis", [1, "mfccMel", 1])
        send_cmd("/ui/cmd/channel/analysis", [1, "meta", 0])
        send_cmd("/ui/cmd/dsp/param", [1, "analysisGainDb", 6.0])
        send_cmd("/ui/cmd/cond/set", [1, "loudnessDb", json.dumps({"inMin": -65.0, "inMax": -5.0})])
        send_cmd("/ui/cmd/meta/set", [1, json.dumps({"phraseThreshDb": -52.0})])
        await writer.drain()
        await pump(0.25)
        send_cmd("/ui/cmd/cue/add", [json.dumps({"id": "cue_full_A", "name": "Full A", "fadeTime": 0.25})])
        await writer.drain()
        await pump(0.25)
        # Mutate ALL 5 steps for Cue B
        send_cmd("/ui/cmd/channel/hwbus", [1, 1])
        send_cmd("/ui/cmd/channel/analysis", [1, "mfccMel", 0])
        send_cmd("/ui/cmd/channel/analysis", [1, "meta", 1])
        send_cmd("/ui/cmd/dsp/param", [1, "analysisGainDb", -3.0])
        send_cmd("/ui/cmd/cond/set", [1, "loudnessDb", json.dumps({"inMin": -48.0, "inMax": 0.0})])
        send_cmd("/ui/cmd/meta/set", [1, json.dumps({"phraseThreshDb": -38.0})])
        await writer.drain()
        await pump(0.25)
        send_cmd("/ui/cmd/cue/add", [json.dumps({"id": "cue_full_B", "name": "Full B", "fadeTime": 0.25})])
        await writer.drain()
        await pump(0.25)
        # Recall Cue A with 0.25s fade and wait for final synced snapshot & cond state!
        send_cmd("/ui/cmd/cue/go", ["cue_full_A", 0.25])
        await writer.drain()
        await pump(0.6)
        snap_rec = received["snapshots"][-1]
        ch1_rec = snap_rec["channels"][0]
        cond_rec = received["cond_states"][-1] if received["cond_states"] else {}
        full_ok = (
            ch1_rec.get("hwBus") == 3
            and ch1_rec.get("analyses", {}).get("mfccMel") is True
            and ch1_rec.get("analyses", {}).get("meta") is False
            and abs(float(ch1_rec.get("params", {}).get("analysisGainDb", 0)) - 6.0) < 0.2
            and abs(float(cond_rec.get("descriptors", {}).get("loudnessDb", {}).get("inMin", 0)) - (-65.0)) < 0.5
            and abs(float(cond_rec.get("metaCfg", {}).get("phraseThreshDb", 0)) - (-52.0)) < 0.5
        )
        check(
            full_ok,
            f"Full Cue recall + fade restored Steps 1-5 (hwBus={ch1_rec.get('hwBus')}, mfcc={ch1_rec.get('analyses',{}).get('mfccMel')}, meta={ch1_rec.get('analyses',{}).get('meta')}, gain={ch1_rec.get('params',{}).get('analysisGainDb')}, inMin={cond_rec.get('descriptors',{}).get('loudnessDb',{}).get('inMin')}, pThresh={cond_rec.get('metaCfg',{}).get('phraseThreshDb')})"
        )

        # 10a-ml: Small-Data ML Timbre Classifier (record 2 real WAVs or synth contrast -> train -> predict -> OSC -> JSON save)
        use_real_wavs = (ROOT / "audio_samples" / "cello_pizz.wav").exists() and (ROOT / "audio_samples" / "hihat_figure.wav").exists()
        send_cmd("/ui/cmd/channel/analysis", [1, "ml", 1])
        send_cmd("/ui/cmd/ml/rename", [1, 0, "Pizz"])
        send_cmd("/ui/cmd/ml/rename", [1, 1, "HiHat"])
        send_cmd("/ui/cmd/ml/config", [1, json.dumps({"smoothFrames": 2, "minLoudDb": -65.0})])
        await writer.drain()
        # Record Class 0
        if use_real_wavs:
            send_cmd("/ui/cmd/test/file", [1, 1, "cello_pizz.wav"])
        else:
            send_cmd("/ui/cmd/test/source", [1, 1, 0, 180.0, 3.0])
        await writer.drain()
        await pump(0.3)
        send_cmd("/ui/cmd/ml/rec", [1, 0])
        await writer.drain()
        await pump(0.9)
        send_cmd("/ui/cmd/ml/rec", [1, -1])
        await writer.drain()
        # Record Class 1
        if use_real_wavs:
            send_cmd("/ui/cmd/test/file", [1, 1, "hihat_figure.wav"])
        else:
            send_cmd("/ui/cmd/test/source", [1, 1, 2, 1800.0, 4.0])
        await writer.drain()
        await pump(0.3)
        send_cmd("/ui/cmd/ml/rec", [1, 1])
        await writer.drain()
        await pump(0.9)
        send_cmd("/ui/cmd/ml/rec", [1, -1])
        await writer.drain()
        # Train model
        received["ml_states"].clear()
        send_cmd("/ui/cmd/ml/train", [1])
        await writer.drain()
        await pump(0.3)
        ml_st = received["ml_states"][-1] if received["ml_states"] else {}
        c0_n = ml_st.get("classes", [{}])[0].get("count", 0) if ml_st.get("classes") else 0
        c1_n = ml_st.get("classes", [{}, {}])[1].get("count", 0) if len(ml_st.get("classes", [])) > 1 else 0
        check(ml_st.get("trained") is True and c0_n >= 3 and c1_n >= 3,
              f"ML Timbre Classifier trained live (Pizz={c0_n} fr, HiHat={c1_n} fr)")

        # Predict Class 1 (currently playing HiHat) & Class 0 (switch back to Pizz) + OSC /ch1/ml/class
        send_cmd("/ui/cmd/route/upsert", [json.dumps({
            "id": "ch1_ml_class", "ch": 1, "source": "mlClass", "mode": "rt",
            "target": "video", "address": "/ch1/ml/class", "raw": True, "gate": True
        })])
        received["ml_frames"].clear()
        received["osc_logs"].clear()
        await writer.drain()
        await pump(0.6)
        pred_hihat = [int(f[2]) for f in received["ml_frames"] if len(f) >= 5 and int(f[1]) == 1]
        if use_real_wavs:
            send_cmd("/ui/cmd/test/file", [1, 1, "cello_pizz.wav"])
        else:
            send_cmd("/ui/cmd/test/source", [1, 1, 0, 180.0, 3.0])
        received["ml_frames"].clear()
        await writer.drain()
        await pump(0.8)
        pred_pizz = [int(f[2]) for f in received["ml_frames"] if len(f) >= 5 and int(f[1]) == 1]
        has_ml_osc = any(len(l) >= 2 and l[1] == "/ch1/ml/class" for l in received["osc_logs"])
        check(
            (1 in pred_hihat) and (0 in pred_pizz),
            f"Live ML prediction distinguished Pizz (class 0) vs HiHat (class 1) (pizz={set(pred_pizz)}, hihat={set(pred_hihat)})"
        )

        # Verify ML model persists inside saved Cuelist JSON & streams OSC
        tmp_ml_json = Path("/tmp/ad_e2e_ml_saved.json")
        try:
            send_cmd("/ui/cmd/cuelist/save", [str(tmp_ml_json)])
            await writer.drain()
            await pump(0.35)
            ml_saved = json.loads(tmp_ml_json.read_text()).get("channels", {}).get("1", {}).get("mlModel", {})
            check(
                has_ml_osc and ml_saved.get("trained") is True and len(ml_saved.get("classes", [])) == 2,
                f"ML routed /ch1/ml/class over OSC & persisted trained model inside Cuelist JSON (osc={has_ml_osc})"
            )
        finally:
            if tmp_ml_json.exists():
                tmp_ml_json.unlink()
        send_cmd("/ui/cmd/test/file", [1, 0, ""])
        await writer.drain()

        # 10a-multisim: Verify 2 strips can simulate DIFFERENT audio files simultaneously with independent per-strip state!
        if use_real_wavs:
            received["overview_frames"].clear()
            send_cmd("/ui/cmd/test/file", [1, 1, "cello_pizz.wav"])
            send_cmd("/ui/cmd/test/file", [2, 1, "hihat_figure.wav"])
            await writer.drain()
            await pump(0.8)
            snap_sim = received["snapshots"][-1]
            c1s = snap_sim["channels"][0]
            c2s = snap_sim["channels"][1]
            ch1_ov = max((float(f[1]) for f in received["overview_frames"] if len(f) > 4), default=-144.0)
            ch2_ov = max((float(f[4]) for f in received["overview_frames"] if len(f) > 4), default=-144.0)
            check(
                c1s.get("testSource") is True and c1s.get("testSourceSel") == "file:cello_pizz.wav"
                and c2s.get("testSource") is True and c2s.get("testSourceSel") == "file:hihat_figure.wav"
                and ch1_ov > -55.0 and ch2_ov > -55.0,
                f"Multi-strip parallel simulation active independently (Ch1={c1s.get('testSourceSel')} {ch1_ov:.1f} dB, Ch2={c2s.get('testSourceSel')} {ch2_ov:.1f} dB)"
            )
            send_cmd("/ui/cmd/test/stop_all", [])
            await writer.drain()
            await pump(0.25)
            snap_stopped = received["snapshots"][-1]
            check(
                snap_stopped["channels"][0].get("testSource") is False
                and snap_stopped["channels"][1].get("testSource") is False,
                "/ui/cmd/test/stop_all cleanly stopped all parallel simulations -> hardware inputs"
            )

        # 10a-v050: Global Mute OSC kill-switch, LPF band-pass, ML minConf, machine-local MIDI (device filter + Latch/Toggle + clear_all)
        cfg_file_midi = ROOT / "config" / "machine.json"
        had_cfg_midi = cfg_file_midi.exists()
        orig_cfg_midi = cfg_file_midi.read_bytes() if had_cfg_midi else None
        try:
            send_cmd("/ui/cmd/dsp/param", [1, "lpfBypass", 0])
            send_cmd("/ui/cmd/dsp/param", [1, "lpfFreq", 850.0])
            send_cmd("/ui/cmd/ml/config", [1, json.dumps({"minConf": 0.65})])
            send_cmd("/ui/cmd/cue/edit", [0, json.dumps({"midiTrigger": {"type": "cc", "cc": 64, "chan": 0, "mode": "toggle"}})])
            send_cmd("/ui/cmd/midi/set_device", ["Morningstar MC6 — Port 1"])
            send_cmd("/ui/cmd/midi/set_transport", ["go", json.dumps({"type": "noteOn", "note": 60, "chan": 0, "mode": "latch"})])
            send_cmd("/ui/cmd/midi/set_transport", ["goback", json.dumps({"type": "cc", "cc": 67, "chan": 0, "mode": "latch"})])
            send_cmd("/ui/cmd/midi/set_transport_mode", ["goback", "toggle"])
            await writer.drain()
            await pump(0.35)
            snap_v05 = received["snapshots"][-1]
            ml_v05 = received["ml_states"][-1] if received["ml_states"] else {}
            ch1_p05 = snap_v05["channels"][0].get("params", {})
            c0_midi = snap_v05["cues"][0].get("midiTrigger", {}) if snap_v05.get("cues") else {}
            mt_v05 = snap_v05.get("midiTransport", {})
            mc_midi = json.loads(cfg_file_midi.read_text()).get("midi", {}) if cfg_file_midi.exists() else {}
            check(
                abs(float(ch1_p05.get("lpfFreq", 0)) - 850.0) < 1.0
                and int(ch1_p05.get("lpfBypass", 1)) == 0
                and abs(float(ml_v05.get("minConf", 0)) - 0.65) < 0.02
                and c0_midi.get("type") == "cc" and c0_midi.get("mode") == "toggle"
                and snap_v05.get("midiDeviceFilter") == "Morningstar MC6 — Port 1"
                and int(mt_v05.get("go", {}).get("note", -1)) == 60
                and mt_v05.get("goback", {}).get("mode") == "toggle"
                and mc_midi.get("inputDevice") == "Morningstar MC6 — Port 1",
                f"LPF (850 Hz), ML minConf (0.65), machine.json MIDI filter & Latch/Toggle persisted (dev={mc_midi.get('inputDevice')})"
            )
            send_cmd("/ui/cmd/midi/clear_all_transport", [])
            await writer.drain()
            await pump(0.25)
            snap_cleared_mt = received["snapshots"][-1]
            check(
                len(snap_cleared_mt.get("midiTransport", {})) == 0,
                "/ui/cmd/midi/clear_all_transport cleanly unbound all MIDI transport mappings"
            )
        finally:
            if had_cfg_midi and orig_cfg_midi is not None:
                cfg_file_midi.write_bytes(orig_cfg_midi)
            elif not had_cfg_midi and cfg_file_midi.exists():
                cfg_file_midi.unlink()

        # Global Mute OSC blocks ALL outgoing OSC (even ping!), then unmute resumes cleanly
        send_cmd("/ui/cmd/osc/mute", [1])
        await writer.drain()
        await pump(0.2)
        received["osc_logs"].clear()
        send_cmd("/ui/cmd/osc/ping", [])
        await writer.drain()
        await pump(0.3)
        muted_snap = received["snapshots"][-1]
        muted_logs = len(received["osc_logs"])
        send_cmd("/ui/cmd/osc/mute", [0])
        await writer.drain()
        await pump(0.2)
        received["osc_logs"].clear()
        send_cmd("/ui/cmd/osc/ping", [])
        await writer.drain()
        await pump(0.3)
        unmuted_logs = len(received["osc_logs"])
        check(
            muted_snap.get("oscMuted") is True and muted_logs == 0 and unmuted_logs >= 1,
            f"Global Mute OSC kill-switch blocked all UDP (muted_logs={muted_logs}) and resumed cleanly (unmuted_logs={unmuted_logs})"
        )

        # 12b. Cuelist Comparator: inspect Cue detail + import Cue from external file (insert + replace)
        send_cmd("/ui/cmd/cue/inspect", [0])
        await writer.drain()
        await pump(0.25)
        det0 = received["cue_details"].get(0, {})
        check(
            bool(det0.get("id")) and isinstance(det0.get("activeChannels"), list) and isinstance(det0.get("openGates"), list),
            f"/ui/cmd/cue/inspect returned structured Cue detail (id={det0.get('id')}, ch={det0.get('activeChannels')})"
        )

        send_cmd("/ui/cmd/cuelist/clear", [])
        await writer.drain()
        await pump(0.25)
        send_cmd("/ui/cmd/cue/import_from_file", ["example_show.json", 1, -1, "insert", 1])
        await writer.drain()
        await pump(0.35)
        snap_imp1 = received["snapshots"][-1]
        cues_imp1 = snap_imp1.get("cues", [])
        check(
            len(cues_imp1) == 1 and cues_imp1[0].get("id") == "cue_2_active" and len(snap_imp1.get("routes", [])) >= 3,
            f"/ui/cmd/cue/import_from_file inserted Cue #2 & merged routes (cues={len(cues_imp1)}, name={cues_imp1[0].get('name') if cues_imp1 else None}, routes={len(snap_imp1.get('routes', []))})"
        )

        send_cmd("/ui/cmd/cue/import_from_file", ["example_show.json", 2, 0, "replace", 1])
        await writer.drain()
        await pump(0.35)
        snap_imp2 = received["snapshots"][-1]
        cues_imp2 = snap_imp2.get("cues", [])
        check(
            len(cues_imp2) == 1 and cues_imp2[0].get("id") == "cue_3_climax",
            f"/ui/cmd/cue/import_from_file replaced Cue 0 cleanly (id={cues_imp2[0].get('id') if cues_imp2 else None})"
        )

        # 12c. Move to Trash (/ui/cmd/cuelist/trash) — moves file to system Trash without emptying Trash
        trash_dummy_name = "_ad_e2e_trash_test.json"
        trash_dummy_path = ROOT / "cues" / trash_dummy_name
        trash_dest_mac = Path.home() / ".Trash" / trash_dummy_name
        try:
            trash_dummy_path.write_text('{"schemaVersion": 1, "name": "Trash Test", "cues": []}\n', encoding="utf-8")
            send_cmd("/ui/cmd/cuelist/trash", [trash_dummy_name])
            await writer.drain()
            await pump(0.4)
            latest_files = received["cuelist_files"][-1] if received["cuelist_files"] else []
            moved_ok = (not trash_dummy_path.exists()) and (trash_dummy_name not in latest_files) and trash_dest_mac.exists()
            check(
                moved_ok,
                f"/ui/cmd/cuelist/trash moved {trash_dummy_name} to system Trash & updated file list"
            )
        finally:
            if trash_dummy_path.exists():
                trash_dummy_path.unlink()
            if trash_dest_mac.exists():
                trash_dest_mac.unlink()

        # 12d. Instrument Strip Presets (/ui/cmd/channel/preset: voice & percussion)
        send_cmd("/ui/cmd/ml/reset", [1])
        await writer.drain()
        await pump(0.2)
        send_cmd("/ui/cmd/channel/preset", [1, "voice"])
        await writer.drain()
        await pump(0.3)
        snap_pv = received["snapshots"][-1]
        ch1_pv = snap_pv["channels"][0]
        ml_pv = received["ml_states"][-1] if received["ml_states"] else {}
        ml_pv_names = [cl.get("name") for cl in ml_pv.get("classes", [])]
        check(
            abs(float(ch1_pv.get("params", {}).get("hpfFreq", 0)) - 85.0) < 0.5
            and int(ch1_pv.get("params", {}).get("pitchAlgo", -1)) == 3
            and int(ch1_pv.get("params", {}).get("onsetMode", -1)) == 2
            and int(ml_pv.get("smoothFrames", 0)) == 2
            and len(ml_pv_names) == 3 and "Voyelles" in ml_pv_names,
            f"/ui/cmd/channel/preset 'voice' configured DSP & 3 vocal ML starter classes ({ml_pv_names})"
        )

        send_cmd("/ui/cmd/channel/preset", [1, "percussion"])
        await writer.drain()
        await pump(0.3)
        snap_pp = received["snapshots"][-1]
        ch1_pp = snap_pp["channels"][0]
        check(
            ch1_pp.get("analyses", {}).get("pitch") is False
            and int(ch1_pp.get("params", {}).get("onsetMode", -1)) == 0
            and abs(float(ch1_pp.get("params", {}).get("antibisMs", 0)) - 45.0) < 0.5,
            "/ui/cmd/channel/preset 'percussion' disabled pitch & set Zero-Latency 45 ms antibis"
        )

        # 10b. Clear Cuelist -> 0 cues
        send_cmd("/ui/cmd/cuelist/clear", [])
        await writer.drain()
        await pump(0.3)
        snap5 = received["snapshots"][-1]
        check(len(snap5.get("cues", [])) == 0 and snap5.get("currentCueId") is None,
              f"/ui/cmd/cuelist/clear emptied cuelist (cues={len(snap5.get('cues', []))})")

        # 11. Clean GUI shutdown: /ui/cmd/system/shutdown stops both sclang/scsynth and bridge!
        send_cmd("/ui/cmd/system/shutdown", [])
        await writer.drain()
        await pump(0.5)
        check(len(received["goodbyes"]) >= 1, "Received /ui/system/goodbye confirmation before shutdown")
        writer.close()

        # Wait up to 3 seconds for BOTH bridge and sclang to exit cleanly on their own
        await asyncio.sleep(1.5)
        check(bridge_proc.poll() is not None, f"Bridge exited cleanly on GUI shutdown (rc={bridge_proc.poll()})")
        check(sc_proc.poll() is not None, f"sclang exited cleanly on GUI shutdown (rc={sc_proc.poll()})")
    finally:
        for proc in (bridge_proc, sc_proc):
            try:
                proc.send_signal(signal.SIGTERM)
                proc.wait(timeout=3)
            except Exception:
                proc.kill()
        subprocess.run(["pkill", "-f", f"scsynth.*{SC_SYNTH_PORT}"], stderr=subprocess.DEVNULL)
        if sc_boot_wrapper.exists():
            sc_boot_wrapper.unlink()

    if failures:
        print(f"RESULT: FAIL ({len(failures)} failed): {failures}")
        return 1
    print("RESULT: PASS - All Step 5 Engine <-> Bridge <-> WebSocket UI E2E tests passed.")
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(run_e2e()))
