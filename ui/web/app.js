// analysis-and-descriptors — Clean Stage-Ready Web UI (Cuelist-First + Dynamic OSC)
//
// Invariant: Zero DSP, conditioning, Cuelist, or external OSC routing logic here.
// Every user action sends `/ui/cmd/*` over WebSocket -> bridge -> UDP OSC -> sclang.
// Graphs are hidden by default (display:none when OFF) and rendered via requestAnimationFrame
// only when enabled, keeping the interface clean and accessible for novice operators.

(() => {
  "use strict";

  const NUM_CHANNELS = 16;
  const SCOPE_LEN = 160;
  const NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

  const SOURCE_LABELS = {
    loudnessDb: "Volume",
    onset: "Attaque (Onset)",
    pitchMidi: "Hauteur (MIDI)",
    pitchHz: "Hauteur (Hz)",
    centroid: "Brillance (Centroid)",
    flatness: "Bruit (Flatness)",
    novelty: "Nouveauté spectrale",
    speed: "Vitesse / Activité",
    onsetDensity: "Densité (evts/s)",
    tempoBpm: "Tempo (BPM)",
    loudness_mean: "Volume moyen",
    loudness_slope: "Tendance Volume",
    centroid_mean: "Brillance moyenne",
    centroid_slope: "Tendance Brillance",
    spread: "Dispersion (Spread)",
    rolloffLow: "Rolloff Bas",
    rolloffMid: "Rolloff Médian",
    rolloffHigh: "Rolloff Haut",
    crest: "Crête (Crest)",
    grainerEnv: "Enveloppe Grainer",
    mfcc: "MFCC (13)",
    mel: "MelBands (16)",
  };

  // Dynamic OSC address generator tailored to target destination application
  const APP_PRESETS = {
    resolume: {
      label: "Resolume",
      defaultPort: 7000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/composition/layers/${ch}/clips/1/connect`;
        if (source === "loudnessDb") return `/composition/layers/${ch}/video/opacity/values`;
        if (source === "centroid") return `/composition/layers/${ch}/video/effects/colorize/color/hue`;
        if (source === "speed") return `/composition/layers/${ch}/video/position/scale/values`;
        return `/composition/layers/${ch}/video/${source.toLowerCase()}`;
      },
    },
    touchdesigner: {
      label: "TouchDesigner",
      defaultPort: 9000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => `/td/ch${ch}/${mode === "snapshot" ? "snap_" : ""}${source}`,
    },
    max: {
      label: "Max/MSP",
      defaultPort: 8000,
      defaultRate: 100,
      addressFor: (ch, source, mode) => `/max/ch${ch}/${mode === "snapshot" ? "snap/" : ""}${source}`,
    },
    millumin: {
      label: "Millumin",
      defaultPort: 5000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/millumin/action/launchNextColumn`;
        if (source === "loudnessDb") return `/millumin/layer:layer${ch}/opacity`;
        return `/millumin/layer:layer${ch}/${source}`;
      },
    },
    lights: {
      label: "Lumière / DMX",
      defaultPort: 7000,
      defaultRate: 30,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/lights/ch${ch}/flash`;
        if (source === "loudnessDb") return `/lights/ch${ch}/dimmer`;
        return `/lights/ch${ch}/${source}`;
      },
    },
    qlab: {
      label: "QLab / Chataigne",
      defaultPort: 53000,
      defaultRate: 40,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/cue/${ch}/start`;
        return `/ad/ch${ch}/${source}`;
      },
    },
    custom: {
      label: "Perso",
      defaultPort: 9000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => `/ad/ch${ch}/${mode === "snapshot" ? "snap_" : ""}${source}`,
    },
  };

  const state = {
    connected: false,
    shuttingDown: false,
    snapshot: null,
    machineInfo: null,
    selectedCueIdx: 0,
    focusCh: 1,
    advancedMode: false,
    graphsVisible: false, // Hidden by default for novice clarity!
    showAll16: false,     // Only active channels shown by default!
    cpuAvg: 0,
    overview: Array.from({ length: NUM_CHANNELS }, () => ({
      rmsDb: -120,
      loudNorm: 0,
      gateOpen: 0,
      onsetFlashUntil: 0,
    })),
    focusTelem: {
      loudDb: -120, loudNorm: 0, grainerEnv: 0,
      pitchMidi: 0, pitchNorm: 0, pitchConf: 0, pitchHeld: 0,
      centMidi: 0, centNorm: 0, flatDb: -100, flatNorm: 0, noveltyNorm: 0,
      speed: 0, onsetDensity: 0, tempoBpm: 0,
      loudMean: 0, loudSlope: 0.5, centMean: 0, centSlope: 0.5,
    },
    scope: {
      loud: new Float32Array(SCOPE_LEN),
      cent: new Float32Array(SCOPE_LEN),
      pitch: new Float32Array(SCOPE_LEN),
      env: new Float32Array(SCOPE_LEN),
      onset: new Uint8Array(SCOPE_LEN),
      head: 0,
      pendingOnset: false,
    },
    oscLog: [],
    oscPaused: false,
  };

  let ws = null;
  let reconnectTimer = null;

  const $ = (id) => document.getElementById(id);
  const clamp01 = (v) => (v < 0 ? 0 : v > 1 ? 1 : v);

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
    setTimeout(() => el.remove(), 3800);
  }

  // =========================================================================
  // WebSocket Transport
  // =========================================================================

  function sendCmd(address, args = []) {
    if (!ws || ws.readyState !== WebSocket.OPEN) {
      if (!state.shuttingDown) showToast("warn", "Non connecté au moteur");
      return;
    }
    ws.send(JSON.stringify({ address, args }));
  }

  function connectWs() {
    if (state.shuttingDown) return;
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    ws = new WebSocket(`${proto}//${location.host}/ws`);

    ws.onopen = () => {
      state.connected = true;
      updateConnectionBadge();
      sendCmd("/ui/cmd/sync", []);
    };

    ws.onclose = () => {
      state.connected = false;
      updateConnectionBadge();
      if (!state.shuttingDown) {
        clearTimeout(reconnectTimer);
        reconnectTimer = setTimeout(connectWs, 1500);
      }
    };

    ws.onerror = () => ws.close();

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
    if (address === "/ui/system/goodbye") {
      state.shuttingDown = true;
      state.connected = false;
      updateConnectionBadge();
      $("shutdown-msg").textContent = String(
        args[0] || "SuperCollider et le bridge sont arrêtés. Vous pouvez fermer cet onglet."
      );
      $("shutdown-overlay").classList.remove("hidden");
      try { ws.close(); } catch (_) {}
      return;
    }

    if (address === "/ui/state/snapshot") {
      if (typeof args[0] === "string") {
        try {
          state.snapshot = JSON.parse(args[0]);
          if (state.snapshot.focusCh) state.focusCh = state.snapshot.focusCh;
          if (state.snapshot.currentCueIndex !== null && state.snapshot.currentCueIndex !== undefined) {
            state.selectedCueIdx = state.snapshot.currentCueIndex;
          }
          renderSnapshotUI();
        } catch (e) {
          console.error("[ui] Snapshot JSON error:", e);
        }
      }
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

      if (state.graphsVisible) {
        const sc = state.scope;
        sc.loud[sc.head] = clamp01(ft.loudNorm);
        sc.cent[sc.head] = clamp01(ft.centNorm);
        sc.pitch[sc.head] = clamp01(ft.pitchNorm);
        sc.env[sc.head] = clamp01(ft.grainerEnv);
        sc.onset[sc.head] = sc.pendingOnset ? 1 : 0;
        sc.pendingOnset = false;
        sc.head = (sc.head + 1) % SCOPE_LEN;
      }
      return;
    }

    if (address === "/ui/telem/onset") {
      const ch = Number(args[0] || 1);
      if (ch >= 1 && ch <= NUM_CHANNELS) {
        state.overview[ch - 1].onsetFlashUntil = performance.now() + 140;
      }
      if (ch === state.focusCh && state.graphsVisible) {
        state.scope.pendingOnset = true;
      }
      return;
    }

    if (address === "/ui/osc/log") {
      if (state.oscPaused || !state.advancedMode) return;
      state.oscLog.unshift({
        target: String(args[0] ?? ""),
        address: String(args[1] ?? ""),
        kind: String(args[2] ?? "rt"),
        argsStr: String(args[3] ?? ""),
      });
      if (state.oscLog.length > 50) state.oscLog.length = 50;
      renderOscMonitor();
      return;
    }

    if (address === "/ui/notify") {
      showToast(String(args[0] ?? "info"), String(args[1] ?? ""));
    }
  }

  function updateConnectionBadge() {
    $("conn-dot").classList.toggle("online", state.connected);
    const lbl = $("conn-label");
    lbl.classList.toggle("online", state.connected);
    lbl.textContent = state.connected ? "EN LIGNE" : "HORS LIGNE";
  }

  // =========================================================================
  // Authoritative Snapshot Rendering
  // =========================================================================

  function renderSnapshotUI() {
    const snap = state.snapshot;
    if (!snap) return;

    $("project-name").textContent = snap.projectName || "Sans titre";
    $("sr-readout").textContent = `${((snap.sampleRate || 48000) / 1000).toFixed(1)} kHz`;

    const activeCue =
      snap.currentCueIndex !== null && snap.currentCueIndex !== undefined
        ? snap.cues[snap.currentCueIndex]
        : null;
    $("active-cue-label").textContent = activeCue ? activeCue.name : "Aucune Cue active";
    renderCueDetails(activeCue);
    renderCuelist(snap.cues || [], snap.currentCueIndex);
    renderChannelsStrip(snap.channels || []);
    renderTargetsBar(snap.targets || []);
    renderRoutesTable(snap.routes || []);

    // Focus channel controls (Learn, Test, Advanced DSP)
    const fCh = (snap.channels || []).find((c) => c.ch === state.focusCh);
    $("focus-ch-num").textContent = String(state.focusCh);
    $("learn-ch-num").textContent = String(state.focusCh);
    if (fCh) {
      const nameIn = $("focus-ch-name");
      if (document.activeElement !== nameIn) nameIn.value = fCh.name || `Ch ${fCh.ch}`;

      const btnLearn = $("btn-learn");
      btnLearn.classList.toggle("is-learning", !!fCh.learning);
      btnLearn.innerHTML = fCh.learning
        ? `■ Stop Learn (Ch ${fCh.ch})`
        : `● Learn (Ch ${fCh.ch})`;

      const btnTest = $("btn-test-source");
      btnTest.classList.toggle("is-on", !!fCh.testSource);
      btnTest.textContent = fCh.testSource ? "Test ON" : "Test OFF";

      const btnDsp = $("btn-focus-dsp");
      btnDsp.textContent = fCh.active ? "DSP ON" : "DSP BYPASS";
      btnDsp.classList.toggle("is-on", !!fCh.active);
      $("btn-blk-pitch").classList.toggle("is-on", !!fCh.blocks?.pitch);
      $("btn-blk-spectral").classList.toggle("is-on", !!fCh.blocks?.spectral);
      $("btn-blk-mfcc").classList.toggle("is-on", !!fCh.blocks?.mfccMel);

      syncParamSliders(fCh.params || {});
    }

    if (snap.oscStats) {
      const s = snap.oscStats;
      $("osc-stats-line").textContent =
        `RT: ${s.sentContinuous} · Prio: ${s.sentPriority} · RateDrop: ${s.droppedRate} · Deadband: ${s.droppedDeadband}`;
    }
  }

  function renderCuelist(cues, activeIdx) {
    $("cue-count-badge").textContent = `${cues.length} Cue${cues.length > 1 ? "s" : ""}`;
    const list = $("cuelist-items");
    list.innerHTML = "";
    cues.forEach((cue, idx) => {
      const row = document.createElement("div");
      row.className = "cue-row";
      if (idx === activeIdx) row.classList.add("active");
      if (idx === state.selectedCueIdx) row.classList.add("selected");

      const openGatesCount = cue.gates
        ? Object.values(cue.gates).filter(Boolean).length
        : 0;
      const pills = [`<span class="cue-pill">fade ${cue.fadeTime ?? 0}s</span>`];
      if (openGatesCount > 0) pills.push(`<span class="cue-pill">${openGatesCount} OSC ON</span>`);
      if (cue.autoFollowSec) pills.push(`<span class="cue-pill auto">auto ${cue.autoFollowSec}s</span>`);
      if (cue.audioTriggers && cue.audioTriggers.length) {
        pills.push(`<span class="cue-pill trig">⚡ ${cue.audioTriggers.length} trigger audio</span>`);
      }

      const goBtn = document.createElement("button");
      goBtn.className = `btn btn-xs ${idx === activeIdx ? "is-on" : ""}`;
      goBtn.textContent = idx === activeIdx ? "ACTIVE" : "GO";
      goBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        state.selectedCueIdx = idx;
        goCue(idx);
      });

      row.innerHTML = `
        <div class="cue-num">${idx + 1}</div>
        <div>
          <div class="cue-row-title">${cue.name || cue.id}</div>
          <div class="cue-row-sub">${cue.id}</div>
        </div>
        <div class="cue-badges">${pills.join("")}</div>
      `;
      row.appendChild(goBtn);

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

  function renderCueDetails(cue) {
    const box = $("cue-details");
    if (!cue) {
      box.textContent = "Sélectionnez une Cue puis cliquez sur GO.";
      return;
    }
    const parts = [`Fade ${cue.fadeTime ?? 0} s`];
    if (cue.oneShots && cue.oneShots.length) parts.push(`${cue.oneShots.length} one-shot(s)`);
    if (cue.autoFollowSec) parts.push(`Auto-follow ${cue.autoFollowSec} s`);
    if (cue.audioTriggers && cue.audioTriggers.length) parts.push(`${cue.audioTriggers.length} trigger(s) audio`);
    box.textContent = parts.join(" · ");
  }

  function renderChannelsStrip(channels) {
    const activeCount = channels.filter((c) => c.active).length;
    $("active-ch-badge").textContent = `${activeCount} actif${activeCount > 1 ? "s" : ""} / ${NUM_CHANNELS}`;
    $("btn-show-all-ch").textContent = state.showAll16 ? "Masquer inactifs" : "Voir les 16 canaux";

    const visible = state.showAll16
      ? channels
      : channels.filter((c) => c.active || c.ch === state.focusCh);

    const wrap = $("channels-strip");
    wrap.innerHTML = "";
    visible.forEach((chObj) => {
      const ch = chObj.ch;
      const card = document.createElement("div");
      card.className = `ch-card ${ch === state.focusCh ? "focused" : ""} ${chObj.active ? "" : "inactive"}`;
      card.innerHTML = `
        <div class="ch-head">
          <span>CH ${ch}</span>
          <span class="ch-onset-led" id="ch-led-${ch}"></span>
        </div>
        <div class="ch-name">${chObj.name || "Ch " + ch}</div>
        <div class="ch-meter-track"><div class="ch-meter-fill" id="ch-meter-${ch}"></div></div>
      `;
      card.addEventListener("click", () => {
        state.focusCh = ch;
        sendCmd("/ui/cmd/focus", [ch]);
        renderSnapshotUI();
      });
      card.addEventListener("dblclick", () => {
        sendCmd("/ui/cmd/dsp/channel", [ch, chObj.active ? 0 : 1]);
      });
      wrap.appendChild(card);
    });
  }

  function renderTargetsBar(targets) {
    const wrap = $("targets-bar");
    wrap.innerHTML = "";
    targets.forEach((t) => {
      const chip = document.createElement("div");
      chip.className = `target-chip ${t.enabled ? "" : "off"}`;
      const presetLabel = APP_PRESETS[t.appPreset]?.label || t.appPreset || "Perso";
      chip.innerHTML = `
        <strong>${t.id}</strong>
        <span class="preset-tag">${presetLabel}</span>
        <span style="color:var(--muted)">${t.host}:${t.port}</span>
      `;
      const toggleBtn = document.createElement("button");
      toggleBtn.className = `btn btn-xs ${t.enabled ? "is-on" : ""}`;
      toggleBtn.textContent = t.enabled ? "ON" : "OFF";
      toggleBtn.addEventListener("click", () => {
        sendCmd("/ui/cmd/target/enable", [t.id, t.enabled ? 0 : 1]);
      });
      const editBtn = document.createElement("button");
      editBtn.className = "btn btn-xs";
      editBtn.textContent = "✎";
      editBtn.title = "Modifier la destination OSC";
      editBtn.addEventListener("click", () => openTargetModal(t));
      chip.appendChild(toggleBtn);
      chip.appendChild(editBtn);
      wrap.appendChild(chip);
    });
  }

  function renderRoutesTable(routes) {
    const tbl = $("all-routes-table");
    tbl.innerHTML = "";
    if (!routes.length) {
      tbl.innerHTML = `<div style="color:var(--muted);font-size:12px;padding:8px;">Aucune route OSC. Cliquez sur <strong>+ Route OSC</strong> pour créer un envoi.</div>`;
      return;
    }
    routes.forEach((r) => {
      const row = document.createElement("div");
      row.className = `route-row ${r.gate ? "open" : ""}`;

      const gBtn = document.createElement("button");
      gBtn.className = `btn btn-xs ${r.gate ? "is-on" : ""}`;
      gBtn.textContent = r.gate ? "ON" : "OFF";
      gBtn.title = "OSC Gate instantané (coupe ou ouvre l'envoi OSC sans couper l'analyse)";
      gBtn.addEventListener("click", () => sendCmd("/ui/cmd/gate", [r.id, r.gate ? 0 : 1]));

      const srcLabel = SOURCE_LABELS[r.source] || r.source;
      const modeLabel = r.mode === "onset" ? "Attaque" : r.mode === "snapshot" ? "Snapshot" : "Continu";
      const info = document.createElement("div");
      info.innerHTML = `
        <div class="route-addr">${r.address}</div>
        <div class="route-sub">Ch ${r.ch} · ${srcLabel} (${modeLabel}) → <strong>${r.target}</strong> ${r.raw ? "· brut" : `· [${Number(r.outMin).toFixed(1)}..${Number(r.outMax).toFixed(1)}]`}</div>
      `;

      const editBtn = document.createElement("button");
      editBtn.className = "btn btn-xs";
      editBtn.textContent = "✎";
      editBtn.title = "Modifier l'adresse OSC ou le mapping";
      editBtn.addEventListener("click", () => openRouteModal(r));

      row.appendChild(gBtn);
      row.appendChild(info);
      row.appendChild(editBtn);
      tbl.appendChild(row);
    });
  }

  function syncParamSliders(params) {
    const defaults = {
      onsetMode: 0, analysisGainDb: 0, hpfFreq: 40, gateThreshDb: -90,
      grainerGain: 4.0, grainerThresh: 40, antibisMs: 150, proba: 100, specThresh: 0.5,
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

  function renderOscMonitor() {
    $("osc-monitor").innerHTML = state.oscLog
      .map(
        (m) =>
          `<div class="osc-line"><span class="osc-kind kind-${m.kind}">${m.kind}</span><span style="color:var(--muted)">${m.target}</span><span>${m.address}</span><span style="color:var(--green)">${m.argsStr}</span></div>`
      )
      .join("");
  }

  // =========================================================================
  // Dynamic Route & Target Modals
  // =========================================================================

  function populateRouteModalDropdowns() {
    const chSel = $("rt-ch");
    chSel.innerHTML = "";
    for (let i = 1; i <= NUM_CHANNELS; i++) {
      const chObj = state.snapshot?.channels?.find((c) => c.ch === i);
      const opt = document.createElement("option");
      opt.value = String(i);
      opt.textContent = `Ch ${i}${chObj?.name && chObj.name !== "Ch " + i ? " — " + chObj.name : ""}`;
      chSel.appendChild(opt);
    }

    const tgSel = $("rt-target");
    tgSel.innerHTML = "";
    (state.snapshot?.targets || []).forEach((t) => {
      const preset = APP_PRESETS[t.appPreset]?.label || "Perso";
      const opt = document.createElement("option");
      opt.value = t.id;
      opt.textContent = `${t.id} (${preset} — ${t.host}:${t.port})`;
      tgSel.appendChild(opt);
    });
  }

  function autoGenerateRouteAddress() {
    const ch = Number($("rt-ch").value || 1);
    const source = $("rt-source").value || "loudnessDb";
    const mode = $("rt-mode").value || "rt";
    const tid = $("rt-target").value;
    const tObj = (state.snapshot?.targets || []).find((t) => t.id === tid);
    const presetKey = tObj?.appPreset || (tid === "lights" ? "lights" : tid === "audio" ? "max" : "touchdesigner");
    const preset = APP_PRESETS[presetKey] || APP_PRESETS.custom;
    $("rt-address").value = preset.addressFor(ch, source, mode);
  }

  function openRouteModal(routeObj = null) {
    populateRouteModalDropdowns();
    const isEdit = !!routeObj;
    $("route-modal-title").textContent = isEdit ? `Modifier la route : ${routeObj.id}` : "Nouvelle Route OSC";
    $("rt-id").value = isEdit ? routeObj.id : "";
    $("rt-ch").value = String(isEdit ? routeObj.ch : state.focusCh);
    if (isEdit && routeObj.target) $("rt-target").value = routeObj.target;
    $("rt-source").value = isEdit ? routeObj.source : "loudnessDb";
    $("rt-mode").value = isEdit ? routeObj.mode : "rt";
    $("rt-outMin").value = String(isEdit ? (routeObj.outMin ?? 0) : 0);
    $("rt-outMax").value = String(isEdit ? (routeObj.outMax ?? 1) : 1);
    $("rt-raw").checked = isEdit ? !!routeObj.raw : false;
    $("rt-gate").checked = isEdit ? !!routeObj.gate : true;
    $("btn-rt-delete").classList.toggle("hidden", !isEdit);

    if (isEdit) {
      $("rt-address").value = routeObj.address;
    } else {
      autoGenerateRouteAddress();
    }
    $("route-modal").classList.remove("hidden");
  }

  function openTargetModal(targetObj = null) {
    const isEdit = !!targetObj;
    $("tg-id").value = isEdit ? targetObj.id : "";
    $("tg-id").disabled = isEdit;
    $("tg-preset").value = isEdit ? (targetObj.appPreset || "custom") : "resolume";
    $("tg-host").value = isEdit ? targetObj.host : "127.0.0.1";
    $("tg-port").value = String(isEdit ? targetObj.port : (APP_PRESETS[$("tg-preset").value]?.defaultPort || 7000));
    $("tg-rate").value = String(isEdit ? targetObj.maxRateHz : (APP_PRESETS[$("tg-preset").value]?.defaultRate || 60));
    $("tg-deadband").value = String(isEdit ? targetObj.defaultDeadband : 0.002);
    $("target-modal").classList.remove("hidden");
  }

  // =========================================================================
  // Machine Hardware & Network Setup Modal (config/machine.json, hors Cues)
  // =========================================================================

  function renderMachineSetup() {
    const info = state.machineInfo;
    if (!info) return;
    const cfg = info.config || {};
    const audio = cfg.audio || {};
    const net = cfg.network || {};

    $("in-dev-readout").textContent = `Audio : ${audio.inDevice || "défaut"}`;

    const fillDevSelect = (selId, devices, current, defaultLabel) => {
      const sel = $(selId);
      if (!sel) return;
      sel.innerHTML = "";
      const defOpt = document.createElement("option");
      defOpt.value = "";
      defOpt.textContent = defaultLabel;
      sel.appendChild(defOpt);
      (devices || []).forEach((name) => {
        const opt = document.createElement("option");
        opt.value = name;
        opt.textContent = name;
        sel.appendChild(opt);
      });
      if (current && !(devices || []).includes(current)) {
        const missing = document.createElement("option");
        missing.value = current;
        missing.textContent = `${current} (débranché)`;
        sel.appendChild(missing);
      }
      sel.value = current || "";
    };

    fillDevSelect("cfg-inDevice", info.inDevices, audio.inDevice, "(Défaut système macOS)");
    fillDevSelect("cfg-outDevice", info.outDevices, audio.outDevice, "(Auto — identique à l'entrée, recommandé)");
    $("cfg-sampleRate").value = String(audio.sampleRate ?? 0);
    $("cfg-bufferSize").value = String(audio.hardwareBufferSize ?? 512);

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
        <input type="text" class="ov-host" value="${host}" />
        <input type="number" class="ov-port" min="1" max="65535" value="${port}" />
      `;
      ovWrap.appendChild(row);
    });
  }

  // =========================================================================
  // 60 fps requestAnimationFrame Loop (Canvas ONLY runs when Graphs == ON!)
  // =========================================================================

  const scopeCanvas = $("scope-canvas");
  const ctx = scopeCanvas.getContext("2d");

  function drawScope() {
    const w = scopeCanvas.width;
    const h = scopeCanvas.height;
    ctx.fillStyle = "#070a0f";
    ctx.fillRect(0, 0, w, h);

    ctx.strokeStyle = "rgba(39, 50, 72, 0.5)";
    ctx.lineWidth = 1;
    for (let g = 1; g < 4; g++) {
      const y = (h * g) / 4;
      ctx.beginPath();
      ctx.moveTo(0, y);
      ctx.lineTo(w, y);
      ctx.stroke();
    }

    const sc = state.scope;
    const dx = w / (SCOPE_LEN - 1);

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

    const drawTrace = (buf, color, lw = 1.6) => {
      ctx.strokeStyle = color;
      ctx.lineWidth = lw;
      ctx.beginPath();
      for (let i = 0; i < SCOPE_LEN; i++) {
        const idx = (sc.head + i) % SCOPE_LEN;
        const x = i * dx;
        const y = h - (clamp01(buf[idx]) * (h - 10) + 5);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.stroke();
    };

    drawTrace(sc.env, "#34d399", 1.2);
    drawTrace(sc.pitch, "#a78bfa", 1.4);
    drawTrace(sc.cent, "#fbbf24", 1.4);
    drawTrace(sc.loud, "#38bdf8", 2.0);
  }

  function animationLoop(nowMs) {
    $("cpu-readout").textContent = `${state.cpuAvg.toFixed(1)}%`;

    for (let i = 0; i < NUM_CHANNELS; i++) {
      const meter = $(`ch-meter-${i + 1}`);
      if (meter) {
        const ov = state.overview[i];
        const pct = clamp01((ov.rmsDb + 72) / 72) * 100;
        meter.style.width = `${pct.toFixed(1)}%`;
        const led = $(`ch-led-${i + 1}`);
        if (led) led.classList.toggle("flash", nowMs < ov.onsetFlashUntil);
      }
    }

    const ft = state.focusTelem;
    $("ro-loud").textContent = ft.loudDb <= -119 ? "-∞ dB" : `${ft.loudDb.toFixed(0)} dB`;
    $("ro-pitch").textContent = ft.pitchMidi > 0 ? `${midiToNote(ft.pitchMidi)} (${ft.pitchMidi.toFixed(0)})` : "—";
    $("ro-cent").textContent = ft.centMidi > 0 ? `${ft.centMidi.toFixed(0)} MIDI` : "—";
    $("ro-speed").textContent = `${ft.onsetDensity.toFixed(1)}/s · ${ft.tempoBpm.toFixed(0)} BPM`;

    if (state.graphsVisible) {
      drawScope();
    }
    requestAnimationFrame(animationLoop);
  }

  // =========================================================================
  // Event Wiring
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
    // View mode toggles
    $("btn-toggle-mode").addEventListener("click", () => {
      state.advancedMode = !state.advancedMode;
      $("advanced-panel").classList.toggle("hidden", !state.advancedMode);
      $("btn-toggle-mode").classList.toggle("is-on", state.advancedMode);
      $("btn-toggle-mode").innerHTML = state.advancedMode
        ? "Mode : <strong>Avancé</strong>"
        : "Mode : <strong>Régie</strong>";
    });

    $("btn-toggle-graphs").addEventListener("click", () => {
      state.graphsVisible = !state.graphsVisible;
      $("graph-section").classList.toggle("hidden", !state.graphsVisible);
      $("btn-toggle-graphs").classList.toggle("is-on", state.graphsVisible);
      $("btn-toggle-graphs").innerHTML = state.graphsVisible
        ? "Graphes : <strong>ON</strong>"
        : "Graphes : <strong>OFF</strong>";
    });

    $("btn-show-all-ch").addEventListener("click", () => {
      state.showAll16 = !state.showAll16;
      if (state.snapshot) renderChannelsStrip(state.snapshot.channels || []);
    });

    // Clean Quit button (stops sclang + scsynth + bridge)
    $("btn-quit").addEventListener("click", () => {
      if (window.confirm("Arrêter proprement le moteur SuperCollider (scsynth + sclang) et fermer le serveur web ?")) {
        state.shuttingDown = true;
        sendCmd("/ui/cmd/system/shutdown", []);
      }
    });

    // Transport & Cuelist
    $("btn-go").addEventListener("click", () => goCue(state.selectedCueIdx));
    $("btn-next").addEventListener("click", () => sendCmd("/ui/cmd/cue/next", [getFadeArg()]));
    $("btn-prev").addEventListener("click", () => sendCmd("/ui/cmd/cue/prev", [getFadeArg()]));
    $("btn-stop").addEventListener("click", () => sendCmd("/ui/cmd/cue/stop", []));
    $("btn-save").addEventListener("click", () => {
      sendCmd("/ui/cmd/cuelist/save", [state.snapshot?.filePath || ""]);
    });

    $("btn-cue-new").addEventListener("click", () => {
      const nextNum = (state.snapshot?.cues?.length || 0) + 1;
      const name = window.prompt("Nom de la nouvelle Cue (mémorise les OSC Gates actuels) :", `${nextNum}. Nouvelle Cue`);
      if (!name) return;
      const fadeStr = window.prompt("Durée de transition fadeTime (secondes) :", "1.0");
      const fade = Number.isFinite(Number(fadeStr)) ? Number(fadeStr) : 1.0;
      const id = `cue_${nextNum}_${Date.now().toString(36).slice(-4)}`;
      sendCmd("/ui/cmd/cue/add", [JSON.stringify({ id, name, fadeTime: fade })]);
    });

    $("btn-cue-capture").addEventListener("click", () => {
      if (state.snapshot?.currentCueIndex === null || state.snapshot?.currentCueIndex === undefined) {
        showToast("warn", "Aucune Cue active à mettre à jour");
        return;
      }
      sendCmd("/ui/cmd/cue/update_gates", [state.snapshot.currentCueIndex]);
    });

    // Quick Learn & Test Source
    $("btn-learn").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      if (fCh?.learning) sendCmd("/ui/cmd/learn/stop", [state.focusCh, 1]);
      else sendCmd("/ui/cmd/learn/start", [state.focusCh]);
    });
    $("btn-learn-reset").addEventListener("click", () => sendCmd("/ui/cmd/learn/reset", [state.focusCh]));

    $("btn-test-source").addEventListener("click", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      const enable = fCh?.testSource ? 0 : 1;
      const mode = Number($("test-mode-select").value || 0);
      sendCmd("/ui/cmd/test/source", [state.focusCh, enable, mode, 440.0, 2.5]);
    });
    $("test-mode-select").addEventListener("change", () => {
      const fCh = state.snapshot?.channels?.find((c) => c.ch === state.focusCh);
      if (fCh?.testSource) {
        sendCmd("/ui/cmd/test/source", [state.focusCh, 1, Number($("test-mode-select").value || 0), 440.0, 2.5]);
      }
    });

    // Advanced channel controls
    $("focus-ch-name").addEventListener("change", (e) => {
      sendCmd("/ui/cmd/channel/name", [state.focusCh, e.target.value]);
    });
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

    ["onsetMode", "analysisGainDb", "hpfFreq", "gateThreshDb", "grainerGain", "grainerThresh", "antibisMs", "proba", "specThresh"].forEach((p) => {
      const el = $(`param-${p}`);
      if (!el) return;
      el.addEventListener("input", () => {
        const val = Number(el.value);
        const vEl = $(`val-${p}`);
        if (vEl) vEl.textContent = val.toFixed(p === "specThresh" ? 2 : p === "grainerGain" || p === "analysisGainDb" ? 1 : 0);
        sendCmd("/ui/cmd/dsp/param", [state.focusCh, p, val]);
      });
    });

    $("btn-osc-pause").addEventListener("click", (e) => {
      state.oscPaused = !state.oscPaused;
      e.target.textContent = state.oscPaused ? "Reprendre" : "Pause";
    });
    $("btn-osc-clear").addEventListener("click", () => {
      state.oscLog = [];
      renderOscMonitor();
    });

    // Dynamic OSC Route Modal
    $("btn-add-route").addEventListener("click", () => openRouteModal(null));
    $("btn-route-close").addEventListener("click", () => $("route-modal").classList.add("hidden"));
    $("btn-rt-autogen").addEventListener("click", autoGenerateRouteAddress);
    ["rt-ch", "rt-target", "rt-source", "rt-mode"].forEach((id) => {
      $(id).addEventListener("change", () => {
        if (!$("rt-id").value) autoGenerateRouteAddress();
      });
    });
    $("btn-rt-save").addEventListener("click", () => {
      const ch = Number($("rt-ch").value || 1);
      const source = $("rt-source").value;
      const target = $("rt-target").value;
      const mode = $("rt-mode").value;
      const id = $("rt-id").value || `ch${ch}_${source}_${target}_${Date.now().toString(36).slice(-3)}`;
      const payload = {
        id,
        ch,
        source,
        mode,
        target,
        address: $("rt-address").value.trim() || `/ad/ch${ch}/${source}`,
        outMin: Number($("rt-outMin").value || 0),
        outMax: Number($("rt-outMax").value || 1),
        raw: $("rt-raw").checked,
        gate: $("rt-gate").checked,
      };
      sendCmd("/ui/cmd/route/upsert", [JSON.stringify(payload)]);
      $("route-modal").classList.add("hidden");
    });
    $("btn-rt-delete").addEventListener("click", () => {
      const rid = $("rt-id").value;
      if (rid) sendCmd("/ui/cmd/route/delete", [rid]);
      $("route-modal").classList.add("hidden");
    });

    // Dynamic Target Modal
    $("btn-add-target").addEventListener("click", () => openTargetModal(null));
    $("btn-target-close").addEventListener("click", () => $("target-modal").classList.add("hidden"));
    $("tg-preset").addEventListener("change", () => {
      const p = APP_PRESETS[$("tg-preset").value];
      if (p) {
        $("tg-port").value = String(p.defaultPort);
        $("tg-rate").value = String(p.defaultRate);
      }
    });
    $("btn-tg-save").addEventListener("click", () => {
      const id = $("tg-id").value.trim().toLowerCase().replace(/[^a-z0-9_-]/g, "_");
      if (!id) {
        showToast("warn", "Saisissez un identifiant de destination");
        return;
      }
      const payload = {
        id,
        appPreset: $("tg-preset").value,
        host: $("tg-host").value.trim() || "127.0.0.1",
        port: Number($("tg-port").value || 9000),
        maxRateHz: Number($("tg-rate").value || 60),
        defaultDeadband: Number($("tg-deadband").value || 0.002),
        enabled: true,
      };
      sendCmd("/ui/cmd/target/upsert", [JSON.stringify(payload)]);
      $("target-modal").classList.add("hidden");
    });

    // Machine Setup Modal
    $("btn-setup").addEventListener("click", () => {
      $("setup-modal").classList.remove("hidden");
      sendCmd("/ui/cmd/machine/scan", []);
    });
    $("btn-setup-close").addEventListener("click", () => $("setup-modal").classList.add("hidden"));
    $("btn-setup-rescan").addEventListener("click", () => sendCmd("/ui/cmd/machine/scan", []));

    const getSelIface = () =>
      (state.machineInfo?.networkInterfaces || []).find((n) => n.id === $("cfg-oscInterface")?.value);
    const fillHosts = (host, bc = null) => {
      document.querySelectorAll("#cfg-targets-overrides .ov-host").forEach((i) => (i.value = host));
      if (bc !== null) $("cfg-broadcastEnabled").checked = bc;
    };
    $("btn-fill-localhost").addEventListener("click", () => fillHosts("127.0.0.1", false));
    $("btn-fill-iface-ip").addEventListener("click", () => { const ni = getSelIface(); if (ni) fillHosts(ni.ip, false); });
    $("btn-fill-iface-bc").addEventListener("click", () => { const ni = getSelIface(); if (ni) fillHosts(ni.broadcast || ni.ip, true); });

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
        targetOverrides[row.dataset.targetId] = {
          host: row.querySelector(".ov-host").value.trim() || "127.0.0.1",
          port: Number(row.querySelector(".ov-port").value || 9000),
        };
      });
      sendCmd("/ui/cmd/machine/apply_network", [
        JSON.stringify({
          oscInterface: $("cfg-oscInterface").value || "lo0",
          oscControlPort: Number($("cfg-oscControlPort").value || 57120),
          webHost: $("cfg-webHost").value || "127.0.0.1",
          broadcastEnabled: $("cfg-broadcastEnabled").checked,
          targetOverrides,
        }),
      ]);
    });

    // Help modal
    $("btn-help").addEventListener("click", () => $("help-modal").classList.remove("hidden"));
    $("btn-help-close").addEventListener("click", () => $("help-modal").classList.add("hidden"));

    // Close modals on backdrop click
    ["setup-modal", "route-modal", "target-modal", "help-modal"].forEach((id) => {
      $(id).addEventListener("click", (e) => {
        if (e.target.id === id) $(id).classList.add("hidden");
      });
    });

    // Keyboard shortcuts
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

  wireControls();
  connectWs();
  requestAnimationFrame(animationLoop);
})();
