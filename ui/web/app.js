// analysis-and-descriptors — Reactive Web UI (strictly decoupled from SuperCollider engine)
//
// Invariant: Zero DSP, conditioning, Cuelist, or external OSC routing logic here.
// Every user action sends `/ui/cmd/*` over WebSocket -> bridge -> UDP OSC -> sclang.
// All state and telemetry come back from sclang (single source of truth).
// Visual rendering (Canvas oscilloscope & 16-ch bargraphs) runs in requestAnimationFrame.

(() => {
  "use strict";

  const NUM_CHANNELS = 16;
  const SCOPE_LEN = 180; // ~6 seconds at 30 Hz
  const NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

  // Authoritative state mirror pushed by sclang `/ui/state/snapshot`
  const state = {
    connected: false,
    snapshot: null,
    machineInfo: null,
    selectedCueIdx: 0,
    focusCh: 1,
    cpuAvg: 0,
    overview: Array.from({ length: NUM_CHANNELS }, () => ({
      rmsDb: -120,
      loudNorm: 0,
      gateOpen: 0,
      onsetFlashUntil: 0,
    })),
    focusTelem: {
      loudDb: -120,
      loudNorm: 0,
      grainerEnv: 0,
      pitchMidi: 0,
      pitchNorm: 0,
      pitchConf: 0,
      pitchHeld: 0,
      centMidi: 0,
      centNorm: 0,
      flatDb: -100,
      flatNorm: 0,
      noveltyNorm: 0,
      speed: 0,
      onsetDensity: 0,
      tempoBpm: 0,
      loudMean: 0,
      loudSlope: 0.5,
      centMean: 0,
      centSlope: 0.5,
    },
    scope: {
      loud: new Float32Array(SCOPE_LEN),
      cent: new Float32Array(SCOPE_LEN),
      pitch: new Float32Array(SCOPE_LEN),
      env: new Float32Array(SCOPE_LEN),
      speed: new Float32Array(SCOPE_LEN),
      onset: new Uint8Array(SCOPE_LEN),
      head: 0,
      pendingOnset: false,
    },
    oscLog: [],
    oscPaused: false,
  };

  let ws = null;
  let reconnectTimer = null;

  // =========================================================================
  // WebSocket Transport (JSON <-> Bridge <-> Binary OSC)
  // =========================================================================

  function sendCmd(address, args = []) {
    if (!ws || ws.readyState !== WebSocket.OPEN) {
      showToast("warn", "Non connecté au bridge WebSocket");
      return;
    }
    ws.send(JSON.stringify({ address, args }));
  }

  function connectWs() {
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    const url = `${proto}//${location.host}/ws`;
    ws = new WebSocket(url);

    ws.onopen = () => {
      state.connected = true;
      updateConnectionBadge();
      sendCmd("/ui/cmd/sync", []);
    };

    ws.onclose = () => {
      state.connected = false;
      updateConnectionBadge();
      clearTimeout(reconnectTimer);
      reconnectTimer = setTimeout(connectWs, 1500);
    };

    ws.onerror = () => {
      ws.close();
    };

    ws.onmessage = (ev) => {
      try {
        const msg = JSON.parse(ev.data);
        handleIncomingOsc(msg.address, msg.args || []);
      } catch (err) {
        console.error("[ui] WS parse error:", err);
      }
    };
  }

  function handleIncomingOsc(address, args) {
    if (address === "/ui/state/snapshot") {
      if (typeof args[0] === "string") {
        try {
          state.snapshot = JSON.parse(args[0]);
          if (state.snapshot.focusCh) state.focusCh = state.snapshot.focusCh;
          if (
            state.snapshot.currentCueIndex !== null &&
            state.snapshot.currentCueIndex !== undefined
          ) {
            state.selectedCueIdx = state.snapshot.currentCueIndex;
          }
          renderSnapshotUI();
        } catch (e) {
          console.error("[ui] Snapshot JSON error:", e);
        }
      }
      return;
    }

    if (address === "/ui/telem/overview") {
      state.cpuAvg = Number(args[0] || 0);
      for (let i = 0; i < NUM_CHANNELS; i++) {
        const base = 1 + i * 3;
        if (base + 2 < args.length) {
          state.overview[i].rmsDb = Number(args[base]);
          state.overview[i].loudNorm = Number(args[base + 1]);
          state.overview[i].gateOpen = Number(args[base + 2]);
        }
      }
      return;
    }

    if (address === "/ui/telem/focus") {
      const ch = Number(args[0] || 1);
      if (ch !== state.focusCh) return;
      const ft = state.focusTelem;
      ft.loudDb = Number(args[1] ?? -120);
      ft.loudNorm = Number(args[2] ?? 0);
      ft.grainerEnv = Number(args[3] ?? 0);
      ft.pitchMidi = Number(args[4] ?? 0);
      ft.pitchNorm = Number(args[5] ?? 0);
      ft.pitchConf = Number(args[6] ?? 0);
      ft.pitchHeld = Number(args[7] ?? 0);
      ft.centMidi = Number(args[8] ?? 0);
      ft.centNorm = Number(args[9] ?? 0);
      ft.flatDb = Number(args[10] ?? -100);
      ft.flatNorm = Number(args[11] ?? 0);
      ft.noveltyNorm = Number(args[12] ?? 0);
      ft.speed = Number(args[13] ?? 0);
      ft.onsetDensity = Number(args[14] ?? 0);
      ft.tempoBpm = Number(args[15] ?? 0);
      ft.loudMean = Number(args[16] ?? 0);
      ft.loudSlope = Number(args[17] ?? 0.5);
      ft.centMean = Number(args[18] ?? 0);
      ft.centSlope = Number(args[19] ?? 0.5);

      // Push sample into oscilloscope ring buffer
      const sc = state.scope;
      sc.loud[sc.head] = clamp01(ft.loudNorm);
      sc.cent[sc.head] = clamp01(ft.centNorm);
      sc.pitch[sc.head] = clamp01(ft.pitchNorm);
      sc.env[sc.head] = clamp01(ft.grainerEnv);
      sc.speed[sc.head] = clamp01(ft.speed);
      sc.onset[sc.head] = sc.pendingOnset ? 1 : 0;
      sc.pendingOnset = false;
      sc.head = (sc.head + 1) % SCOPE_LEN;
      return;
    }

    if (address === "/ui/telem/onset") {
      const ch = Number(args[0] || 1);
      if (ch >= 1 && ch <= NUM_CHANNELS) {
        state.overview[ch - 1].onsetFlashUntil = performance.now() + 140;
      }
      if (ch === state.focusCh) {
        state.scope.pendingOnset = true;
      }
      return;
    }

    if (address === "/ui/osc/log") {
      if (state.oscPaused) return;
      state.oscLog.unshift({
        target: String(args[0] ?? ""),
        address: String(args[1] ?? ""),
        kind: String(args[2] ?? "rt"),
        argsStr: String(args[3] ?? ""),
      });
      if (state.oscLog.length > 60) state.oscLog.length = 60;
      renderOscMonitor();
      return;
    }

    if (address === "/ui/machine/info") {
      if (typeof args[0] === "string") {
        try {
          state.machineInfo = JSON.parse(args[0]);
          renderMachineSetup();
        } catch (e) {
          console.error("[ui] Machine info JSON error:", e);
        }
      }
      return;
    }

    if (address === "/ui/notify") {
      showToast(String(args[0] ?? "info"), String(args[1] ?? ""));
    }
  }

  // =========================================================================
  // DOM Helpers & Initial 16-Channel Matrix Construction
  // =========================================================================

  const $ = (id) => document.getElementById(id);

  function clamp01(v) {
    return v < 0 ? 0 : v > 1 ? 1 : v;
  }

  function midiToNote(m) {
    if (!m || m <= 0 || m > 127) return "—";
    const r = Math.round(m);
    const oct = Math.floor(r / 12) - 1;
    return `${NOTE_NAMES[((r % 12) + 12) % 12]}${oct}`;
  }

  function showToast(level, msg) {
    const c = $("toast-container");
    const el = document.createElement("div");
    el.className = `toast ${level}`;
    el.textContent = msg;
    c.appendChild(el);
    setTimeout(() => el.remove(), 3400);
  }

  function updateConnectionBadge() {
    const dot = $("conn-dot");
    const lbl = $("conn-label");
    dot.classList.toggle("online", state.connected);
    lbl.classList.toggle("online", state.connected);
    lbl.textContent = state.connected ? "LIVE" : "OFFLINE";
  }

  function build16ChannelCards() {
    const grid = $("channels-grid");
    grid.innerHTML = "";
    for (let ch = 1; ch <= NUM_CHANNELS; ch++) {
      const card = document.createElement("div");
      card.className = "ch-card inactive";
      card.id = `ch-card-${ch}`;
      card.innerHTML = `
        <div class="ch-head">
          <span>CH ${ch}</span>
          <span class="ch-onset-led" id="ch-led-${ch}"></span>
        </div>
        <div class="ch-name" id="ch-name-${ch}">Ch ${ch}</div>
        <div class="ch-meter-track"><div class="ch-meter-fill" id="ch-meter-${ch}"></div></div>
        <div class="ch-badges">
          <div>
            <span class="mini-pill" id="ch-dsp-${ch}">DSP</span>
            <span class="mini-pill" id="ch-bp-${ch}">P</span>
            <span class="mini-pill" id="ch-bs-${ch}">S</span>
            <span class="mini-pill" id="ch-bm-${ch}">M</span>
          </div>
          <span class="mini-pill" id="ch-gates-${ch}">G0</span>
        </div>
      `;
      card.addEventListener("click", () => {
        state.focusCh = ch;
        clearScope();
        sendCmd("/ui/cmd/focus", [ch]);
        renderSnapshotUI();
      });
      grid.appendChild(card);
    }
  }

  function clearScope() {
    state.scope.loud.fill(0);
    state.scope.cent.fill(0);
    state.scope.pitch.fill(0);
    state.scope.env.fill(0);
    state.scope.speed.fill(0);
    state.scope.onset.fill(0);
    state.scope.head = 0;
  }

  // =========================================================================
  // Render Authoritative Snapshot (Structural UI Updates)
  // =========================================================================

  function renderSnapshotUI() {
    const snap = state.snapshot;
    if (!snap) return;

    $("project-name").textContent = snap.projectName || "Untitled";
    $("sr-readout").textContent = `${((snap.sampleRate || 48000) / 1000).toFixed(1)} kHz`;

    const activeCue =
      snap.currentCueIndex !== null && snap.currentCueIndex !== undefined
        ? snap.cues[snap.currentCueIndex]
        : null;
    $("active-cue-label").textContent = activeCue ? activeCue.name : "—";

    // Count open OSC gates per channel
    const gateCounts = new Array(NUM_CHANNELS).fill(0);
    (snap.routes || []).forEach((r) => {
      if (r.gate && r.ch >= 1 && r.ch <= NUM_CHANNELS) {
        gateCounts[r.ch - 1]++;
      }
    });

    // Update 16-channel cards
    (snap.channels || []).forEach((chObj) => {
      const ch = chObj.ch;
      const card = $(`ch-card-${ch}`);
      if (!card) return;
      card.classList.toggle("focused", ch === state.focusCh);
      card.classList.toggle("inactive", !chObj.active);
      $(`ch-name-${ch}`).textContent = chObj.name || `Ch ${ch}`;
      $(`ch-dsp-${ch}`).classList.toggle("on", !!chObj.active);
      $(`ch-bp-${ch}`).classList.toggle("on", !!(chObj.active && chObj.blocks?.pitch));
      $(`ch-bs-${ch}`).classList.toggle("on", !!(chObj.active && chObj.blocks?.spectral));
      $(`ch-bm-${ch}`).classList.toggle("on", !!(chObj.active && chObj.blocks?.mfccMel));
      const gEl = $(`ch-gates-${ch}`);
      const gc = gateCounts[ch - 1];
      gEl.textContent = `G${gc}`;
      gEl.classList.toggle("gate-on", gc > 0);
    });

    // Update Focus Channel header & controls
    const fCh = (snap.channels || []).find((c) => c.ch === state.focusCh);
    $("focus-ch-num").textContent = String(state.focusCh);
    $("focus-gates-ch").textContent = String(state.focusCh);
    if (fCh) {
      const nameIn = $("focus-ch-name");
      if (document.activeElement !== nameIn) {
        nameIn.value = fCh.name || `Ch ${fCh.ch}`;
      }
      const btnDsp = $("btn-focus-dsp");
      btnDsp.textContent = fCh.active ? "DSP ON" : "DSP BYPASS";
      btnDsp.classList.toggle("is-on", !!fCh.active);

      $("btn-blk-pitch").classList.toggle("is-on", !!fCh.blocks?.pitch);
      $("btn-blk-spectral").classList.toggle("is-on", !!fCh.blocks?.spectral);
      $("btn-blk-mfcc").classList.toggle("is-on", !!fCh.blocks?.mfccMel);

      const btnLearn = $("btn-learn");
      btnLearn.classList.toggle("is-learning", !!fCh.learning);
      btnLearn.textContent = fCh.learning ? "■ STOP LEARN" : "● LEARN (p05/p95)";

      const btnTest = $("btn-test-source");
      btnTest.classList.toggle("is-on", !!fCh.testSource);
      btnTest.textContent = fCh.testSource ? "Test ON" : "Test OFF";

      syncParamSliders(fCh.params || {});
    }

    // Update OSC stats summary
    if (snap.oscStats) {
      const s = snap.oscStats;
      $("osc-stats-line").textContent =
        `RT: ${s.sentContinuous} · Prio: ${s.sentPriority} · RateDrop: ${s.droppedRate} · Deadband: ${s.droppedDeadband}`;
    }

    renderFocusRoutes(snap.routes || []);
    renderCuelist(snap.cues || [], snap.currentCueIndex);
    renderAllRoutesTable(snap.routes || []);
    renderTargets(snap.targets || []);
    renderCueDetails(activeCue);
  }

  function syncParamSliders(params) {
    const defaults = {
      onsetMode: 0,
      analysisGainDb: 0,
      hpfFreq: 40,
      gateThreshDb: -90,
      grainerGain: 4.0,
      grainerThresh: 40,
      antibisMs: 150,
      proba: 100,
      specThresh: 0.5,
    };
    Object.keys(defaults).forEach((k) => {
      const el = $(`param-${k}`);
      if (!el || document.activeElement === el) return;
      const val = params[k] !== undefined ? params[k] : defaults[k];
      el.value = String(val);
      const vEl = $(`val-${k}`);
      if (vEl) vEl.textContent = Number(val).toFixed(k === "specThresh" ? 2 : k === "grainerGain" || k === "analysisGainDb" ? 1 : 0);
    });
  }

  function renderFocusRoutes(routes) {
    const wrap = $("focus-routes-list");
    const chRoutes = routes.filter((r) => r.ch === state.focusCh);
    if (!chRoutes.length) {
      wrap.innerHTML = `<span style="color:var(--muted);font-size:11px;">Aucune route OSC configurée sur le canal ${state.focusCh}.</span>`;
      return;
    }
    wrap.innerHTML = "";
    chRoutes.forEach((r) => {
      const btn = document.createElement("button");
      btn.className = `gate-btn ${r.gate ? "open" : ""}`;
      btn.innerHTML = `<span class="g-dot"></span><span>${r.source} (${r.mode}) → ${r.target}:${r.address}</span>`;
      btn.addEventListener("click", () => {
        sendCmd("/ui/cmd/gate", [r.id, r.gate ? 0 : 1]);
      });
      wrap.appendChild(btn);
    });
  }

  function renderCuelist(cues, activeIdx) {
    $("cue-count-badge").textContent = `${cues.length} Cues`;
    const list = $("cuelist-items");
    list.innerHTML = "";
    cues.forEach((cue, idx) => {
      const row = document.createElement("div");
      row.className = "cue-row";
      if (idx === activeIdx) row.classList.add("active");
      if (idx === state.selectedCueIdx) row.classList.add("selected");
      const metaParts = [`fade ${cue.fadeTime ?? 0}s`];
      if (cue.autoFollowSec) metaParts.push(`auto ${cue.autoFollowSec}s`);
      if (cue.audioTriggers && cue.audioTriggers.length) metaParts.push(`${cue.audioTriggers.length} trig`);
      row.innerHTML = `
        <div class="cue-row-title">${cue.name || cue.id}</div>
        <div class="cue-row-meta">${metaParts.join(" · ")}</div>
      `;
      row.addEventListener("click", () => {
        state.selectedCueIdx = idx;
        renderCuelist(cues, activeIdx);
      });
      row.addEventListener("dblclick", () => {
        state.selectedCueIdx = idx;
        goCue(idx);
      });
      list.appendChild(row);
    });
  }

  function renderAllRoutesTable(routes) {
    const tbl = $("all-routes-table");
    tbl.innerHTML = "";
    routes.forEach((r) => {
      const row = document.createElement("div");
      row.className = "route-row";
      const gBtn = document.createElement("button");
      gBtn.className = `btn btn-xs ${r.gate ? "is-on" : ""}`;
      gBtn.textContent = r.gate ? "OPEN" : "MUTE";
      gBtn.addEventListener("click", () => sendCmd("/ui/cmd/gate", [r.id, r.gate ? 0 : 1]));

      const info = document.createElement("div");
      info.innerHTML = `
        <div class="route-addr">Ch${r.ch} ${r.source} <span style="color:var(--muted)">[${r.mode}]</span> → ${r.address}</div>
        <div class="route-sub">target: ${r.target} · range [${Number(r.outMin).toFixed(2)}..${Number(r.outMax).toFixed(2)}]</div>
      `;

      const chTag = document.createElement("span");
      chTag.className = "mini-pill";
      chTag.textContent = r.id;

      row.appendChild(gBtn);
      row.appendChild(info);
      row.appendChild(chTag);
      tbl.appendChild(row);
    });
  }

  function renderTargets(targets) {
    const wrap = $("targets-list");
    wrap.innerHTML = "";
    targets.forEach((t) => {
      const row = document.createElement("div");
      row.className = "target-row";
      row.innerHTML = `
        <div><strong>${t.id}</strong> <span style="color:var(--muted)">${t.host}:${t.port} · ${t.maxRateHz}Hz</span></div>
      `;
      const btn = document.createElement("button");
      btn.className = `btn btn-xs ${t.enabled ? "is-on" : ""}`;
      btn.textContent = t.enabled ? "ON" : "OFF";
      btn.addEventListener("click", () => sendCmd("/ui/cmd/target/enable", [t.id, t.enabled ? 0 : 1]));
      row.appendChild(btn);
      wrap.appendChild(row);
    });
  }

  function renderCueDetails(cue) {
    const box = $("cue-details");
    if (!cue) {
      box.textContent = "Aucune Cue active.";
      return;
    }
    const oneShots = (cue.oneShots || []).map(
      (o) => `${o.target}:${o.address} ${JSON.stringify(o.args || [])}`
    );
    const trigs = (cue.audioTriggers || []).map(
      (tr) => `Ch${tr.ch} ${tr.metric} ${tr.op} ${tr.threshold} (hold ${tr.holdSec || 0}s) → ${tr.targetCue}`
    );
    box.innerHTML = `
      <div><strong>ID:</strong> ${cue.id} · <strong>Fade:</strong> ${cue.fadeTime ?? 0}s · <strong>Auto-Follow:</strong> ${cue.autoFollowSec ? cue.autoFollowSec + "s → " + (cue.autoFollowTarget || "next") : "off"}</div>
      <div><strong>One-Shots:</strong> ${oneShots.length ? oneShots.join(" | ") : "aucun"}</div>
      <div><strong>Audio Triggers:</strong> ${trigs.length ? trigs.join(" | ") : "aucun"}</div>
    `;
  }

  function renderOscMonitor() {
    const box = $("osc-monitor");
    box.innerHTML = state.oscLog
      .map(
        (m) =>
          `<div class="osc-line"><span class="osc-kind kind-${m.kind}">${m.kind}</span><span style="color:var(--muted)">${m.target}</span><span>${m.address}</span><span style="color:var(--green)">${m.argsStr}</span></div>`
      )
      .join("");
  }

  // =========================================================================
  // Machine Hardware & Network Setup Modal (config/machine.json, never in Cues)
  // =========================================================================

  function renderMachineSetup() {
    const info = state.machineInfo;
    if (!info) return;
    const cfg = info.config || {};
    const audio = cfg.audio || {};
    const net = cfg.network || {};

    // Topbar input device badge
    $("in-dev-readout").textContent = `IN: ${audio.inDevice || "Défaut système"}`;

    // Populate audio input/output device selects
    const fillDevSelect = (selId, devices, current) => {
      const sel = $(selId);
      if (!sel) return;
      sel.innerHTML = "";
      const defOpt = document.createElement("option");
      defOpt.value = "";
      defOpt.textContent = "(Défaut système macOS)";
      sel.appendChild(defOpt);
      (devices || []).forEach((name) => {
        const opt = document.createElement("option");
        opt.value = name;
        opt.textContent = name;
        sel.appendChild(opt);
      });
      if (current && !(devices || []).includes(current)) {
        const missingOpt = document.createElement("option");
        missingOpt.value = current;
        missingOpt.textContent = `${current} (débranché)`;
        sel.appendChild(missingOpt);
      }
      sel.value = current || "";
    };

    fillDevSelect("cfg-inDevice", info.inDevices, audio.inDevice);
    fillDevSelect("cfg-outDevice", info.outDevices, audio.outDevice);
    $("cfg-sampleRate").value = String(audio.sampleRate ?? 48000);
    $("cfg-bufferSize").value = String(audio.hardwareBufferSize ?? 512);

    // Populate macOS network interfaces select
    const ifSel = $("cfg-oscInterface");
    ifSel.innerHTML = "";
    (info.networkInterfaces || []).forEach((ni) => {
      const opt = document.createElement("option");
      opt.value = ni.id;
      opt.textContent = `${ni.id} — ${ni.label} (${ni.ip})`;
      ifSel.appendChild(opt);
    });
    ifSel.value = net.oscInterface || "lo0";

    $("cfg-oscControlPort").value = String(net.oscControlPort ?? 57120);
    $("cfg-webHost").value = net.webHost || "127.0.0.1";
    $("cfg-broadcastEnabled").checked = !!net.broadcastEnabled;

    // Populate per-target host:port machine overrides
    const ovWrap = $("cfg-targets-overrides");
    ovWrap.innerHTML = "";
    const targets = state.snapshot?.targets || [];
    const overrides = net.targetOverrides || {};
    const targetIds = Array.from(new Set([...targets.map((t) => t.id), ...Object.keys(overrides)])).sort();

    targetIds.forEach((tid) => {
      const tCur = targets.find((t) => t.id === tid);
      const ov = overrides[tid] || {};
      const host = ov.host || tCur?.host || "127.0.0.1";
      const port = ov.port || tCur?.port || 9000;
      const row = document.createElement("div");
      row.className = "target-ov-row";
      row.dataset.targetId = tid;
      row.innerHTML = `
        <strong>${tid}</strong>
        <input type="text" class="ov-host" value="${host}" placeholder="IP destination (ex. 192.168.1.50)" />
        <input type="number" class="ov-port" min="1" max="65535" value="${port}" />
      `;
      ovWrap.appendChild(row);
    });
  }

  function getSelectedInterfaceObj() {
    const id = $("cfg-oscInterface")?.value;
    return (state.machineInfo?.networkInterfaces || []).find((n) => n.id === id) || null;
  }

  function fillAllOverrideHosts(newHost, enableBroadcast = null) {
    document.querySelectorAll("#cfg-targets-overrides .ov-host").forEach((inp) => {
      inp.value = newHost;
    });
    if (enableBroadcast !== null) {
      $("cfg-broadcastEnabled").checked = enableBroadcast;
    }
  }

  // =========================================================================
  // 60 fps requestAnimationFrame Visual Loop (Canvas Scope + 16-ch Meters)
  // =========================================================================

  const scopeCanvas = $("scope-canvas");
  const ctx = scopeCanvas.getContext("2d");

  function drawScope() {
    const w = scopeCanvas.width;
    const h = scopeCanvas.height;
    ctx.fillStyle = "#070a0f";
    ctx.fillRect(0, 0, w, h);

    // Grid lines
    ctx.strokeStyle = "rgba(39, 50, 72, 0.55)";
    ctx.lineWidth = 1;
    for (let g = 1; g < 4; g++) {
      const y = (h * g) / 4;
      ctx.beginPath();
      ctx.moveTo(0, y);
      ctx.lineTo(w, y);
      ctx.stroke();
    }

    // Grainer threshold reference line (dashed green)
    const threshPct = Number($("param-grainerThresh")?.value ?? 40);
    const yThresh = h - (clamp01(threshPct / 100) * (h - 14) + 7);
    ctx.save();
    ctx.setLineDash([5, 5]);
    ctx.strokeStyle = "rgba(52, 211, 153, 0.45)";
    ctx.beginPath();
    ctx.moveTo(0, yThresh);
    ctx.lineTo(w, yThresh);
    ctx.stroke();
    ctx.restore();

    const sc = state.scope;
    const dx = w / (SCOPE_LEN - 1);

    // Onset vertical markers
    ctx.strokeStyle = "rgba(251, 113, 133, 0.7)";
    ctx.lineWidth = 1.5;
    for (let i = 0; i < SCOPE_LEN; i++) {
      const idx = (sc.head + i) % SCOPE_LEN;
      if (sc.onset[idx]) {
        const x = i * dx;
        ctx.beginPath();
        ctx.moveTo(x, 0);
        ctx.lineTo(x, h);
        ctx.stroke();
      }
    }

    const drawTrace = (buf, color, lineWidth = 1.6) => {
      ctx.strokeStyle = color;
      ctx.lineWidth = lineWidth;
      ctx.beginPath();
      for (let i = 0; i < SCOPE_LEN; i++) {
        const idx = (sc.head + i) % SCOPE_LEN;
        const x = i * dx;
        const y = h - (clamp01(buf[idx]) * (h - 14) + 7);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.stroke();
    };

    drawTrace(sc.env, "#34d399", 1.3);
    drawTrace(sc.speed, "#f472b6", 1.3);
    drawTrace(sc.pitch, "#a78bfa", 1.6);
    drawTrace(sc.cent, "#fbbf24", 1.6);
    drawTrace(sc.loud, "#38bdf8", 2.1);
  }

  function animationLoop(nowMs) {
    // 1. CPU & 16-ch bargraphs + onset LEDs
    $("cpu-readout").textContent = `${state.cpuAvg.toFixed(1)}%`;
    for (let i = 0; i < NUM_CHANNELS; i++) {
      const ov = state.overview[i];
      const pct = clamp01((ov.rmsDb + 72) / 72) * 100;
      const meter = $(`ch-meter-${i + 1}`);
      if (meter) meter.style.width = `${pct.toFixed(1)}%`;
      const led = $(`ch-led-${i + 1}`);
      if (led) led.classList.toggle("flash", nowMs < ov.onsetFlashUntil);
    }

    // 2. Focus Channel numeric readouts
    const ft = state.focusTelem;
    $("ro-loud").textContent = ft.loudDb <= -119 ? "-∞ dB" : `${ft.loudDb.toFixed(1)} dB`;
    $("ro-loud-sub").textContent = `norm ${ft.loudNorm.toFixed(2)} · mean ${ft.loudMean.toFixed(2)} · slope ${ft.loudSlope.toFixed(2)}`;

    $("ro-pitch").textContent =
      ft.pitchMidi > 0 ? `${ft.pitchMidi.toFixed(1)} (${midiToNote(ft.pitchMidi)})` : "— MIDI";
    $("ro-pitch-sub").textContent = `conf ${ft.pitchConf.toFixed(2)}${ft.pitchHeld ? " · HELD" : ""}`;

    $("ro-cent").textContent = ft.centMidi > 0 ? `${ft.centMidi.toFixed(1)} MIDI` : "— MIDI";
    $("ro-cent-sub").textContent = `flat ${ft.flatDb.toFixed(1)} dB · nov ${ft.noveltyNorm.toFixed(2)}`;

    $("ro-speed").textContent = ft.speed.toFixed(2);
    $("ro-speed-sub").textContent = `${ft.onsetDensity.toFixed(1)} evts/s · ${ft.tempoBpm.toFixed(0)} BPM`;

    // 3. 60 fps Canvas scope
    drawScope();

    requestAnimationFrame(animationLoop);
  }

  // =========================================================================
  // UI Event Wiring (All actions send /ui/cmd/* to sclang)
  // =========================================================================

  function getFadeArg() {
    const raw = $("fade-override").value.trim();
    if (raw === "") return -1.0;
    const n = Number(raw);
    return Number.isFinite(n) && n >= 0 ? n : -1.0;
  }

  function goCue(idx) {
    sendCmd("/ui/cmd/cue/go", [idx, getFadeArg()]);
  }

  function wireControls() {
    $("btn-go").addEventListener("click", () => goCue(state.selectedCueIdx));
    $("btn-next").addEventListener("click", () => sendCmd("/ui/cmd/cue/next", [getFadeArg()]));
    $("btn-prev").addEventListener("click", () => sendCmd("/ui/cmd/cue/prev", [getFadeArg()]));
    $("btn-stop").addEventListener("click", () => sendCmd("/ui/cmd/cue/stop", []));
    $("btn-sync").addEventListener("click", () => sendCmd("/ui/cmd/sync", []));
    $("btn-save").addEventListener("click", () => {
      const curPath = state.snapshot?.filePath || "";
      sendCmd("/ui/cmd/cuelist/save", [curPath]);
    });

    // Focus channel name
    $("focus-ch-name").addEventListener("change", (e) => {
      sendCmd("/ui/cmd/channel/name", [state.focusCh, e.target.value]);
    });

    // Focus DSP channel & heavy block toggles
    $("btn-focus-dsp").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      sendCmd("/ui/cmd/dsp/channel", [state.focusCh, fCh?.active ? 0 : 1]);
    });
    $("btn-blk-pitch").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      sendCmd("/ui/cmd/dsp/block", [state.focusCh, "pitch", fCh?.blocks?.pitch ? 0 : 1]);
    });
    $("btn-blk-spectral").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      sendCmd("/ui/cmd/dsp/block", [state.focusCh, "spectral", fCh?.blocks?.spectral ? 0 : 1]);
    });
    $("btn-blk-mfcc").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      sendCmd("/ui/cmd/dsp/block", [state.focusCh, "mfccMel", fCh?.blocks?.mfccMel ? 0 : 1]);
    });

    // Learn & Reset
    $("btn-learn").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      if (fCh?.learning) {
        sendCmd("/ui/cmd/learn/stop", [state.focusCh, 1]);
      } else {
        sendCmd("/ui/cmd/learn/start", [state.focusCh]);
      }
    });
    $("btn-learn-reset").addEventListener("click", () => {
      sendCmd("/ui/cmd/learn/reset", [state.focusCh]);
    });

    // Internal test source toggle
    $("btn-test-source").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      const enable = fCh?.testSource ? 0 : 1;
      const mode = Number($("test-mode-select").value || 0);
      sendCmd("/ui/cmd/test/source", [state.focusCh, enable, mode, 440.0, 2.5]);
    });
    $("test-mode-select").addEventListener("change", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      if (fCh?.testSource) {
        const mode = Number($("test-mode-select").value || 0);
        sendCmd("/ui/cmd/test/source", [state.focusCh, 1, mode, 440.0, 2.5]);
      }
    });

    // DSP parameter sliders & selects
    const paramNames = [
      "onsetMode",
      "analysisGainDb",
      "hpfFreq",
      "gateThreshDb",
      "grainerGain",
      "grainerThresh",
      "antibisMs",
      "proba",
      "specThresh",
    ];
    paramNames.forEach((p) => {
      const el = $(`param-${p}`);
      if (!el) return;
      el.addEventListener("input", () => {
        const val = Number(el.value);
        const vEl = $(`val-${p}`);
        if (vEl) vEl.textContent = val.toFixed(p === "specThresh" ? 2 : p === "grainerGain" || p === "analysisGainDb" ? 1 : 0);
        sendCmd("/ui/cmd/dsp/param", [state.focusCh, p, val]);
      });
    });

    // Machine Audio & Network Setup modal
    $("btn-setup").addEventListener("click", () => {
      $("setup-modal").classList.remove("hidden");
      sendCmd("/ui/cmd/machine/scan", []);
    });
    $("btn-setup-close").addEventListener("click", () => {
      $("setup-modal").classList.add("hidden");
    });
    $("setup-modal").addEventListener("click", (e) => {
      if (e.target.id === "setup-modal") $("setup-modal").classList.add("hidden");
    });
    $("btn-setup-rescan").addEventListener("click", () => {
      sendCmd("/ui/cmd/machine/scan", []);
      showToast("info", "Scan des cartes son et interfaces réseau...");
    });

    $("btn-fill-localhost").addEventListener("click", () => fillAllOverrideHosts("127.0.0.1", false));
    $("btn-fill-iface-ip").addEventListener("click", () => {
      const ni = getSelectedInterfaceObj();
      if (ni) fillAllOverrideHosts(ni.ip, false);
    });
    $("btn-fill-iface-bc").addEventListener("click", () => {
      const ni = getSelectedInterfaceObj();
      if (ni) fillAllOverrideHosts(ni.broadcast || ni.ip, true);
    });

    $("btn-apply-audio").addEventListener("click", () => {
      const payload = {
        inDevice: $("cfg-inDevice").value,
        outDevice: $("cfg-outDevice").value,
        sampleRate: Number($("cfg-sampleRate").value || 0),
        hardwareBufferSize: Number($("cfg-bufferSize").value || 0),
      };
      sendCmd("/ui/cmd/machine/apply_audio", [JSON.stringify(payload)]);
    });

    $("btn-apply-network").addEventListener("click", () => {
      const targetOverrides = {};
      document.querySelectorAll("#cfg-targets-overrides .target-ov-row").forEach((row) => {
        const tid = row.dataset.targetId;
        const host = row.querySelector(".ov-host").value.trim() || "127.0.0.1";
        const port = Number(row.querySelector(".ov-port").value || 9000);
        targetOverrides[tid] = { host, port };
      });
      const payload = {
        oscInterface: $("cfg-oscInterface").value || "lo0",
        oscControlPort: Number($("cfg-oscControlPort").value || 57120),
        webHost: $("cfg-webHost").value || "127.0.0.1",
        broadcastEnabled: $("cfg-broadcastEnabled").checked,
        targetOverrides,
      };
      sendCmd("/ui/cmd/machine/apply_network", [JSON.stringify(payload)]);
    });

    // OSC Monitor controls
    $("btn-osc-pause").addEventListener("click", (e) => {
      state.oscPaused = !state.oscPaused;
      e.target.textContent = state.oscPaused ? "Resume" : "Pause";
      e.target.classList.toggle("is-on", state.oscPaused);
    });
    $("btn-osc-clear").addEventListener("click", () => {
      state.oscLog = [];
      renderOscMonitor();
    });

    // Keyboard shortcuts (Space = Next, Left/Right = Prev/Next)
    window.addEventListener("keydown", (e) => {
      if (["INPUT", "SELECT", "TEXTAREA"].includes(document.activeElement?.tagName)) return;
      if (e.code === "Space" || e.code === "ArrowRight") {
        e.preventDefault();
        sendCmd("/ui/cmd/cue/next", [getFadeArg()]);
      } else if (e.code === "ArrowLeft") {
        e.preventDefault();
        sendCmd("/ui/cmd/cue/prev", [getFadeArg()]);
      }
    });
  }

  // Boot UI
  build16ChannelCards();
  wireControls();
  connectWs();
  requestAnimationFrame(animationLoop);
})();
