// analysis-and-descriptors — Console-Strip Web UI
//
// Invariant: Zero DSP, conditioning, Cuelist, or external OSC routing logic here.
// Every user action sends `/ui/cmd/*` over WebSocket -> bridge -> UDP OSC -> sclang.
// Graphs are ON by default (compact) and dynamically render ONLY enabled analyses
// for the focused strip (completely hidden when toggled OFF).

(() => {
  "use strict";

  const NUM_STRIPS = 16;
  const SCOPE_LEN = 160;
  const NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

  // Clean semantic OSC address segment per analyzed parameter
  const SOURCE_OSC_SLUGS = {
    loudnessDb: "loudness",
    truePeakDb: "loudness/peak",
    loudnessDeriv: "loudness/deriv",
    onset: "onset",
    grainerEnv: "envelope",
    pitchMidi: "pitch/midi",
    pitchHz: "pitch/hz",
    pitchConf: "pitch/conf",
    centroid: "centroid",
    flatness: "flatness",
    novelty: "novelty",
    spread: "spread",
    rolloffLow: "rolloff/low",
    rolloffMid: "rolloff/mid",
    rolloffHigh: "rolloff/high",
    crest: "crest",
    speed: "speed",
    onsetDensity: "onset_density",
    tempoBpm: "tempo/bpm",
    musicalEnergy: "meta/energy",
    phraseActive: "meta/phrase/active",
    phraseDuration: "meta/phrase/duration",
    silenceDuration: "meta/silence/duration",
    dutyCycle: "meta/duty_cycle",
    rhythmicRegularity: "meta/regularity",
    melodicContour: "meta/melody/contour",
    pitchRange: "meta/melody/range",
    pitchStability: "meta/melody/stability",
    tonality: "meta/tonality",
    timbreFlux: "meta/timbre_flux",
    ensembleVoices: "ensemble/voices",
    ensembleEnergy: "ensemble/energy",
    ensembleDensity: "ensemble/density",
    loudness_mean: "loudness/mean",
    loudness_slope: "loudness/slope",
    centroid_mean: "centroid/mean",
    centroid_slope: "centroid/slope",
    mfcc: "mfcc",
    mel: "mel",
    mlClass: "ml/class",
    mlConf: "ml/conf",
    mlProbs: "ml/probs",
    mlProb0: "ml/prob/1",
    mlProb1: "ml/prob/2",
    mlProb2: "ml/prob/3",
    mlProb3: "ml/prob/4",
    mlProb4: "ml/prob/5",
    mlProb5: "ml/prob/6",
  };

  function analysisModuleForSource(src) {
    if (["loudnessDb", "truePeakDb", "loudnessDeriv"].includes(src)) return "loudness";
    if (["grainerEnv", "onset"].includes(src)) return "onset";
    if (["pitchMidi", "pitchHz", "pitchConf"].includes(src)) return "pitch";
    if (["mfcc", "mel"].includes(src)) return "mfccMel";
    if (["mlClass", "mlConf", "mlProbs", "mlProb0", "mlProb1", "mlProb2", "mlProb3", "mlProb4", "mlProb5"].includes(src)) return "ml";
    if (["centroid", "spread", "flatness", "rolloffLow", "rolloffMid", "rolloffHigh", "crest", "novelty"].includes(src)) return "spectral";
    return "meta";
  }

  function oscSlugFor(source) {
    return SOURCE_OSC_SLUGS[source] || String(source || "val").toLowerCase();
  }

  const APP_PRESETS = {
    resolume: {
      label: "Resolume",
      defaultPort: 7000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/composition/layers/${ch}/clips/1/connect`;
        if (source === "loudnessDb") return `/composition/layers/${ch}/video/opacity/values`;
        if (source === "centroid") return `/composition/layers/${ch}/video/effects/colorize/color/hue`;
        const slug = oscSlugFor(source);
        return `/composition/layers/${ch}/video/${mode === "snapshot" ? "snap/" : ""}${slug}`;
      },
    },
    touchdesigner: {
      label: "TouchDesigner",
      defaultPort: 9000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => `/td/ch${ch}/${mode === "snapshot" ? "snap/" : ""}${oscSlugFor(source)}`,
    },
    max: {
      label: "Max/MSP",
      defaultPort: 8000,
      defaultRate: 100,
      addressFor: (ch, source, mode) => `/max/ch${ch}/${mode === "snapshot" ? "snap/" : ""}${oscSlugFor(source)}`,
    },
    millumin: {
      label: "Millumin",
      defaultPort: 5000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/millumin/action/launchNextColumn`;
        if (source === "loudnessDb") return `/millumin/layer:layer${ch}/opacity`;
        return `/millumin/layer:layer${ch}/${mode === "snapshot" ? "snap/" : ""}${oscSlugFor(source)}`;
      },
    },
    lights: {
      labelKey: "presetLights",
      defaultPort: 7000,
      defaultRate: 30,
      addressFor: (ch, source, mode) => {
        if (mode === "onset" || source === "onset") return `/lights/ch${ch}/flash`;
        if (source === "loudnessDb") return `/lights/ch${ch}/dimmer`;
        return `/lights/ch${ch}/${mode === "snapshot" ? "snap/" : ""}${oscSlugFor(source)}`;
      },
    },
    qlab: {
      label: "QLab",
      defaultPort: 53000,
      defaultRate: 40,
      addressFor: (ch, source, mode) => (mode === "onset" || source === "onset" ? `/cue/${ch}/start` : `/ch${ch}/${mode === "snapshot" ? "snap/" : ""}${oscSlugFor(source)}`),
    },
    custom: {
      labelKey: "presetCustom",
      defaultPort: 9000,
      defaultRate: 60,
      addressFor: (ch, source, mode) => `/ch${ch}/${mode === "snapshot" ? "snap/" : ""}${oscSlugFor(source)}`,
    },
  };

  const state = {
    lang: localStorage.getItem("ad_lang") === "en" ? "en" : "fr",
    theme: localStorage.getItem("ad_theme") || "default",
    workspaceMode: localStorage.getItem("ad_mode") === "show" ? "show" : "edit",
    diagramVisible: localStorage.getItem("ad_diagram") !== "off",
    connected: false,
    shuttingDown: false,
    snapshot: null,
    machineInfo: null,
    cuelistFiles: [],
    audioSamples: [],
    nextCueIdx: null,
    lastActiveCueIdx: undefined,
    focusCh: 1,
    graphsVisible: localStorage.getItem("ad_graphs") !== "off", // ON by default (Edit: between Steps 2 & 3; Show: top of Cuelist)
    stripsViewMode: localStorage.getItem("ad_strips_view") === "active" ? "active" : "all",
    hwLevelsDb: new Float32Array(64).fill(-120),
    hwLevelsCount: 16,
    lastHwPillSigKey: "__init__",
    compare: {
      srcFile: "",
      srcData: null,
      srcIdx: null,
      dstIdx: null,
      dstDetails: {},
    },
    collapsedStages: (() => {
      try { return JSON.parse(localStorage.getItem("ad_collapsed_stages") || "{}"); } catch (_) { return {}; }
    })(),
    condState: null,
    condDrawerOpen: false,
    oscMonOpen: false,
    oscMonPaused: false,
    oscMonMode: localStorage.getItem("ad_osc_mon_mode") === "table" ? "table" : "page",
    oscPageLines: [],
    oscTable: {},
    oscTotalLogged: 0,
    oscLastRtLogMs: 0,
    oscLastRenderMs: 0,
    fadeHideTimer: null,
    cpuAvg: 0,
    udpTotalRate: 0,
    udpPerTarget: {},
    overview: Array.from({ length: NUM_STRIPS }, () => ({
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
    metaLive: {
      musicalEnergy: 0, phraseActive: 0, phraseDurationSec: 0, silenceDurationSec: 0,
      dutyCycle: 0, rhythmicRegularity: 0, melodicContour: 0.5, pitchRangeSemi: 0,
      pitchStability: 1, tonality: 0, timbreFlux: 0,
      ensembleVoices: 0, ensembleActive: 1, ensembleEnergy: 0, ensembleDensity: 0,
    },
    mlState: null,
    mlLive: { trained: false, classIdx: -1, className: "", conf: 0, probs: [0, 0, 0, 0, 0, 0] },
    mfccVec: new Float32Array(13),
    melVec: new Float32Array(16),
    scope: {
      loud: new Float32Array(SCOPE_LEN),
      env: new Float32Array(SCOPE_LEN),
      pitch: new Float32Array(SCOPE_LEN),
      cent: new Float32Array(SCOPE_LEN),
      speed: new Float32Array(SCOPE_LEN),
      metaTrend: new Float32Array(SCOPE_LEN),
      onset: new Uint8Array(SCOPE_LEN),
      head: 0,
      pendingOnset: false,
    },
  };

  let ws = null;
  let reconnectTimer = null;
  let routeAddrManual = false;

  const $ = (id) => document.getElementById(id);
  const clamp01 = (v) => (v < 0 ? 0 : v > 1 ? 1 : v);
  const escapeHtml = (str) => String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
  const URL_PARAMS = new URLSearchParams(window.location.search);
  const IS_COMPARE_WINDOW = URL_PARAMS.get("view") === "compare";
  const t = (key, vars = null) => {
    let str = (window.AD_I18N?.[state.lang]?.[key]) ?? (window.AD_I18N?.fr?.[key]) ?? key;
    if (vars && typeof str === "string") {
      Object.keys(vars).forEach((k) => {
        str = str.replaceAll(`{${k}}`, String(vars[k]));
      });
    }
    return str;
  };
  const sourceLabel = (srcKey) =>
    window.AD_I18N?.[state.lang]?.sources?.[srcKey] ?? window.AD_I18N?.fr?.sources?.[srcKey] ?? srcKey;
  const presetDisplayLabel = (presetKey) => {
    const p = APP_PRESETS[presetKey];
    if (!p) return presetKey || t("presetCustom");
    return p.labelKey ? t(p.labelKey) : p.label;
  };
  const translateBackend = (msg) =>
    window.AD_TRANSLATE_BACKEND ? window.AD_TRANSLATE_BACKEND(msg, state.lang) : String(msg || "");
  const formatStripDisplayName = (chObj) => {
    if (!chObj) return "";
    const nm = chObj.name || "";
    if (!nm || /^Tranche \d+$/.test(nm) || /^Strip \d+$/.test(nm)) {
      return `${t("stripWord")} ${chObj.ch}`;
    }
    return nm;
  };

  function applyLanguage() {
    document.documentElement.lang = state.lang;
    document.title = t("pageTitle");
    $("btn-lang-fr").classList.toggle("active", state.lang === "fr");
    $("btn-lang-en").classList.toggle("active", state.lang === "en");

    // Generic declarative i18n attributes (text, html, tooltips, optgroup labels)
    document.querySelectorAll("[data-i18n]").forEach((el) => {
      el.textContent = t(el.dataset.i18n);
    });
    document.querySelectorAll("[data-i18n-html]").forEach((el) => {
      el.innerHTML = t(el.dataset.i18nHtml);
    });
    document.querySelectorAll("[data-i18n-title]").forEach((el) => {
      const txt = t(el.dataset.i18nTitle);
      el.dataset.tooltip = txt;
      el.removeAttribute("title");
    });
    document.querySelectorAll("[data-i18n-label]").forEach((el) => {
      el.label = t(el.dataset.i18nLabel);
    });

    // Translate every <option> inside Route modal source selector
    document.querySelectorAll("#rt-source option").forEach((opt) => {
      opt.textContent = sourceLabel(opt.value);
    });

    // Topbar toggles
    $("btn-toggle-diagram").innerHTML = state.diagramVisible ? t("diagramOn") : t("diagramOff");
    $("btn-toggle-graphs").innerHTML = state.graphsVisible ? t("graphsOn") : t("graphsOff");
    $("btn-quit").textContent = t("btnQuit");
    if (!state.machineInfo) $("in-dev-readout").textContent = `${t("audioPrefix")}: ${t("audioDefault")}`;
    updateConnectionBadge();

    // SVG block diagram static labels
    $("svg-lbl-in").textContent = t("diagInput");
    $("svg-sub-in").textContent = t("diagInputSub");
    $("svg-lbl-pre").textContent = t("diagPreproc");
    $("svg-sub-pre").textContent = t("diagPreprocSub");
    $("svg-lbl-an").textContent = t("diagAnalyses");
    $("svg-lbl-cond").textContent = t("diagCond");
    $("svg-val-cond").textContent = t("diagCondVal");
    $("svg-sub-cond").textContent = t("diagCondSub");
    $("svg-lbl-osc").textContent = t("diagOsc");
    $("svg-sub-osc").textContent = t("diagOscSub");
    $("svg-lbl-cue").textContent = t("diagCue");
    $("svg-sub-cue").textContent = t("diagCueSub");

    // Cuelist column
    document.querySelector(".cuelist-col .panel-header h2").textContent = t("cuelistTitle");
    $("btn-cuelist-load").textContent = t("btnLoad");
    $("btn-cuelist-save").textContent = t("btnSave");
    $("btn-cuelist-saveas").textContent = t("btnSaveAs");
    $("btn-cuelist-clear").textContent = t("btnClear");
    $("btn-go").textContent = t("btnGo");
    document.querySelector(".fade-inline span").textContent = t("fadeLbl");
    $("btn-cue-new").textContent = t("btnNewCue");
    $("btn-cue-capture").textContent = t("btnCaptureFull");
    document.querySelector(".active-cue-mini .kicker-active").textContent = t("activeKicker");

    // Strip rack & Step 1..5 headings & docs
    const tabsTitleEl = document.querySelector(".tabs-title");
    if (tabsTitleEl) tabsTitleEl.textContent = t("stripsTitle");
    state.lastHwPillSigKey = "__lang__";

    document.querySelector("#stage-1 .stage-title h3").innerHTML = `${t("step1Title")} (${t("stripWord")} <span id="focus-ch-num">${state.focusCh}</span>)`;
    document.querySelector("#stage-1 .info-tag").textContent = t("pureAnalysisTag");
    $("focus-ch-name").placeholder = t("phSourceName");
    const testOpts = $("test-mode-select").options;
    if (testOpts.length >= 4) {
      testOpts[0].textContent = t("testOpt0");
      testOpts[1].textContent = t("testOpt1");
      testOpts[2].textContent = t("testOpt2");
      testOpts[3].textContent = t("testOpt3");
    }
    const s1Labels = document.querySelectorAll("#stage-1 .field-compact span");
    if (s1Labels[0]) s1Labels[0].textContent = t("lblHwBus");
    if (s1Labels[1]) s1Labels[1].textContent = t("lblSourceName");
    const meterLbl = document.querySelector(".meter-head span");
    if (meterLbl) meterLbl.textContent = t("lblInputLevel");

    document.querySelector("#stage-2 .stage-title h3").textContent = t("step2Title");
    document.querySelector("#stage-2 .stage-desc").textContent = t("step2Desc");
    const preLabels = document.querySelectorAll("#stage-2 .preproc-grid label > span");
    if (preLabels[0]) preLabels[0].innerHTML = `${t("lblAnalysisGain")} (<em id="val-analysisGainDb">${$("param-analysisGainDb").value}</em> dB)`;
    if (preLabels[1]) preLabels[1].innerHTML = `${t("lblHpf")} (<em id="val-hpfFreq">${$("param-hpfFreq").value}</em> Hz)`;
    if (preLabels[2]) preLabels[2].innerHTML = `${t("lblGate")} (<em id="val-gateThreshDb">${$("param-gateThreshDb").value}</em> dB)`;

    document.querySelector("#stage-3 .stage-title h3").textContent = t("step3Title");
    document.querySelector("#stage-3 .stage-desc").textContent = t("step3Desc");
    const mapBox = [
      ["loudness", "anLoudTitle", "anLoudDoc"],
      ["onset", "anOnsetTitle", "anOnsetDoc"],
      ["pitch", "anPitchTitle", "anPitchDoc"],
      ["spectral", "anSpectralTitle", "anSpectralDoc"],
      ["mfccMel", "anMfccTitle", "anMfccDoc"],
      ["meta", "anMetaTitle", "anMetaDoc"],
    ];
    mapBox.forEach(([k, tk, dk]) => {
      const box = $(`abox-${k}`);
      if (!box) return;
      const st = box.querySelector(".abox-toggle strong");
      const doc = box.querySelector(".abox-doc");
      if (st) st.textContent = t(tk);
      if (doc) doc.innerHTML = t(dk);
    });
    const onsetOpts = $("param-onsetMode").options;
    if (onsetOpts.length >= 3) {
      onsetOpts[0].textContent = t("onsetOpt0");
      onsetOpts[1].textContent = t("onsetOpt1");
      onsetOpts[2].textContent = t("onsetOpt2");
    }

    document.querySelector("#stage-4 .stage-title h3").textContent = t("step4Title");
    document.querySelector("#stage-4 .stage-desc").innerHTML = t("step4Desc");
    $("btn-learn-reset").textContent = t("btnReset");
    document.querySelector("#stage-5 .stage-title h3").textContent = t("step5Title");
    $("btn-add-target").textContent = t("btnAddTarget");
    $("btn-add-route").textContent = t("btnAddRoute");

    // Modals static texts
    document.querySelector("#load-modal h2").textContent = t("loadTitle");
    document.querySelector("#load-modal .modal-sub").innerHTML = t("loadSub");
    $("btn-load-refresh").textContent = t("btnRefreshList");

    document.querySelector("#setup-modal h2").textContent = t("setupTitle");
    document.querySelector("#setup-modal .modal-sub").innerHTML = t("setupSub");
    $("btn-setup-rescan").textContent = t("btnRefresh");
    $("btn-setup-close").textContent = t("btnClose");
    const setupH3 = document.querySelectorAll("#setup-modal .setup-section h3");
    if (setupH3[0]) setupH3[0].textContent = t("setupAudioH3");
    if (setupH3[1]) setupH3[1].textContent = t("setupNetH3");
    document.querySelector("#setup-modal .setup-tip").innerHTML = t("setupAudioTip");
    $("btn-apply-audio").textContent = t("btnApplyAudio");
    $("btn-apply-network").textContent = t("btnApplyNet");
    $("btn-fill-iface-ip").textContent = t("btnFillIp");
    $("btn-fill-iface-bc").textContent = t("btnFillBc");

    document.querySelector("#help-modal h2").textContent = t("helpTitle");
    document.querySelector("#help-modal .modal-sub").innerHTML = t("helpSub");
    $("btn-help-close").textContent = t("btnClose");

    $("concepts-core-body").innerHTML = t("conceptsCoreHtml");
    if ($("ce-subtitle")) $("ce-subtitle").textContent = t("ceSub");
    if ($("btn-osc-mon-pause")) $("btn-osc-mon-pause").textContent = state.oscMonPaused ? t("btnResume") : t("btnPause");
    if ($("shutdown-msg") && !state.shuttingDown) $("shutdown-msg").textContent = t("shutdownMsgDefault");

    // Force physical input dropdown labels to refresh in active language
    const hwSel = $("focus-hwbus");
    if (hwSel) hwSel.dataset.lang = "";

    // Re-render dynamic state views in selected language
    if (state.snapshot) renderSnapshotUI();
    else {
      $("project-name").textContent = t("subtitleEmpty");
      $("active-cue-label").textContent = t("none");
      $("osc-stats-line").textContent = t("oscStatsFmt", { rate: 0, rt: 0, prio: 0, filt: 0 });
    }
    if (state.machineInfo) renderMachineSetup();
    if (state.condState) renderCondDrawer();
    if (state.mlState) renderMlPanel();
    renderCuelistFiles();
    renderAudioSamplesList();
    updateOscMonButtonLabel();
    if (state.oscMonOpen) renderOscMonitor();
    updateBlockDiagram();
  }

  function updateBlockDiagram() {
    const fCh = getFocusedStrip();
    const srKhz = ((state.snapshot?.sampleRate || 48000) / 1000).toFixed(1);
    const hw = fCh?.hwBus || state.focusCh;
    const params = fCh?.params || {};
    const gainDb = Number(params.analysisGainDb ?? 0).toFixed(1);
    const hpf = Number(params.hpfFreq ?? 40).toFixed(0);
    const an = fCh?.analyses || { loudness: true, onset: true, pitch: true, spectral: true, mfccMel: false, meta: true };

    $("svg-val-in").textContent = `In ${hw} · ${srKhz} kHz`;
    $("svg-val-pre").textContent = `${gainDb} dB · HPF ${hpf} Hz`;
    $("svg-val-osc").textContent = `${state.udpTotalRate} msg/s`;

    ["loudness", "onset", "pitch", "spectral", "mfccMel", "meta"].forEach((k) => {
      const chip = $(`chip-${k}`);
      if (chip) chip.classList.toggle("on", !!an[k]);
    });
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
    setTimeout(() => el.remove(), 3800);
  }

  function getFocusedStrip() {
    return state.snapshot?.channels?.find((c) => c.ch === state.focusCh) || null;
  }

  // =========================================================================
  // WebSocket Transport
  // =========================================================================

  function sendCmd(address, args = []) {
    if (!ws || ws.readyState !== WebSocket.OPEN) {
      if (!state.shuttingDown) showToast("warn", t("toastOffline"));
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
      $("shutdown-msg").textContent = args[0] ? translateBackend(args[0]) : t("shutdownMsgDefault");
      $("shutdown-overlay").classList.remove("hidden");
      try { ws.close(); } catch (_) {}
      return;
    }

    if (address === "/ui/state/snapshot" && typeof args[0] === "string") {
      try {
        state.snapshot = JSON.parse(args[0]);
        if (state.snapshot.focusCh) state.focusCh = state.snapshot.focusCh;
        const cues = state.snapshot.cues || [];
        const activeIdx = state.snapshot.currentCueIndex ?? null;
        if (activeIdx !== state.lastActiveCueIdx || state.nextCueIdx === null || state.nextCueIdx >= cues.length) {
          state.nextCueIdx = activeIdx === null
            ? (cues.length ? 0 : null)
            : (activeIdx + 1 < cues.length ? activeIdx + 1 : null);
        }
        renderSnapshotUI();
      } catch (e) { console.error("[ui] Snapshot parse error:", e); }
      return;
    }

    if (address === "/ui/machine/info" && typeof args[0] === "string") {
      try {
        state.machineInfo = JSON.parse(args[0]);
        renderMachineSetup();
      } catch (e) { console.error("[ui] Machine info parse error:", e); }
      return;
    }

    if (address === "/ui/cuelist/files" && typeof args[0] === "string") {
      try {
        state.cuelistFiles = JSON.parse(args[0]);
        renderCuelistFiles();
        syncCompareFileSelector();
      } catch (e) { console.error("[ui] Files parse error:", e); }
      return;
    }

    if (address === "/ui/cue/detail" && args.length >= 2 && typeof args[1] === "string") {
      try {
        const cIdx = Number(args[0]);
        state.compare.dstDetails[cIdx] = JSON.parse(args[1]);
        if (isCompareVisible()) renderCompareDiff();
      } catch (e) { console.error("[ui] Cue detail parse error:", e); }
      return;
    }

    if (address === "/ui/test/files" && typeof args[0] === "string") {
      try {
        state.audioSamples = JSON.parse(args[0]);
        renderAudioSamplesList();
      } catch (e) { console.error("[ui] Samples parse error:", e); }
      return;
    }

    if (address === "/ui/telem/mfcc") {
      const ch = Number(args[0] || 1);
      if (ch !== state.focusCh) return;
      for (let i = 0; i < 13 && 1 + i < args.length; i++) state.mfccVec[i] = Number(args[1 + i] ?? 0);
      for (let i = 0; i < 16 && 14 + i < args.length; i++) state.melVec[i] = Number(args[14 + i] ?? 0);
      return;
    }

    if (address === "/ui/telem/meta" && args.length >= 16) {
      const ch = Number(args[0] || 1);
      if (ch !== state.focusCh) return;
      const m = state.metaLive;
      m.musicalEnergy = Number(args[1] ?? 0);
      m.phraseActive = Number(args[2] ?? 0);
      m.phraseDurationSec = Number(args[3] ?? 0);
      m.silenceDurationSec = Number(args[4] ?? 0);
      m.dutyCycle = Number(args[5] ?? 0);
      m.rhythmicRegularity = Number(args[6] ?? 0);
      m.melodicContour = Number(args[7] ?? 0.5);
      m.pitchRangeSemi = Number(args[8] ?? 0);
      m.pitchStability = Number(args[9] ?? 1);
      m.tonality = Number(args[10] ?? 0);
      m.timbreFlux = Number(args[11] ?? 0);
      m.ensembleVoices = Number(args[12] ?? 0);
      m.ensembleActive = Math.max(1, Number(args[13] ?? 1));
      m.ensembleEnergy = Number(args[14] ?? 0);
      m.ensembleDensity = Number(args[15] ?? 0);
      return;
    }

    if (address === "/ui/ml/state" && typeof args[1] === "string") {
      try {
        const ch = Number(args[0] || 1);
        if (ch === state.focusCh) {
          state.mlState = JSON.parse(args[1]);
          renderMlPanel();
        }
      } catch (e) { console.error("[ui] ML state parse error:", e); }
      return;
    }

    if (address === "/ui/telem/ml" && args.length >= 11) {
      const ch = Number(args[0] || 1);
      if (ch !== state.focusCh) return;
      const ml = state.mlLive;
      ml.trained = Number(args[1] || 0) > 0;
      ml.classIdx = Number(args[2] ?? -1);
      ml.className = String(args[3] ?? "");
      ml.conf = Number(args[4] ?? 0);
      for (let i = 0; i < 6; i++) ml.probs[i] = Number(args[5 + i] ?? 0);
      return;
    }

    if (address === "/ui/cond/state" && typeof args[1] === "string") {
      try {
        const ch = Number(args[0] || 1);
        if (ch === state.focusCh) {
          state.condState = JSON.parse(args[1]);
          renderCondDrawer();
        }
      } catch (e) { console.error("[ui] Cond state parse error:", e); }
      return;
    }

    if (address === "/ui/telem/fade") {
      updateFadeProgress(Number(args[1] ?? 0));
      return;
    }

    if (address === "/ui/osc/log") {
      if (!state.oscMonPaused) {
        appendOscLog(String(args[0] ?? ""), String(args[1] ?? ""), String(args[2] ?? "rt"), String(args[3] ?? ""));
      }
      return;
    }

    if (address === "/ui/telem/udp") {
      state.udpTotalRate = Number(args[0] || 0);
      try { state.udpPerTarget = args[1] ? JSON.parse(args[1]) : {}; } catch (_) {}
      updateUdpRateDisplay();
      return;
    }

    if (address === "/ui/telem/overview") {
      state.cpuAvg = Number(args[0] || 0);
      for (let i = 0; i < NUM_STRIPS; i++) {
        const base = 1 + i * 3;
        if (base + 2 < args.length) {
          state.overview[i].rmsDb = Number(args[base]);
          state.overview[i].loudNorm = Number(args[base + 1]);
          state.overview[i].gateOpen = Number(args[base + 2]);
        }
      }
      return;
    }

    if (address === "/ui/telem/hw_levels") {
      const n = Math.min(state.hwLevelsDb.length, args.length);
      state.hwLevelsCount = n;
      for (let i = 0; i < n; i++) {
        state.hwLevelsDb[i] = Number(args[i] ?? -120);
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
        const fCh = getFocusedStrip();
        const an = fCh?.analyses || {};
        const sc = state.scope;
        sc.loud[sc.head] = clamp01(ft.loudNorm);
        sc.env[sc.head] = clamp01(ft.grainerEnv);
        sc.pitch[sc.head] = clamp01(ft.pitchNorm);
        sc.cent[sc.head] = clamp01(ft.centNorm);
        sc.speed[sc.head] = clamp01(ft.speed);
        sc.metaTrend[sc.head] = clamp01(ft.loudMean);
        sc.onset[sc.head] = an.onset && sc.pendingOnset ? 1 : 0;
        sc.pendingOnset = false;
        sc.head = (sc.head + 1) % SCOPE_LEN;
      }
      return;
    }

    if (address === "/ui/telem/onset") {
      const ch = Number(args[0] || 1);
      if (ch >= 1 && ch <= NUM_STRIPS) {
        state.overview[ch - 1].onsetFlashUntil = performance.now() + 140;
      }
      const fCh = getFocusedStrip();
      if (ch === state.focusCh && state.graphsVisible && fCh?.analyses?.onset) {
        state.scope.pendingOnset = true;
      }
      return;
    }

    if (address === "/ui/telem/ext_ctrl") {
      const kind = String(args[0] ?? "ext").toUpperCase();
      const detail = String(args[1] ?? "");
      const pill = $("ext-ctrl-pill");
      if (pill) {
        pill.textContent = `🎹 ${kind} ${detail}`;
        pill.classList.add("flash");
        clearTimeout(state.extCtrlTimer);
        state.extCtrlTimer = setTimeout(() => {
          pill.classList.remove("flash");
          const ctrlPort = state.machineInfo?.config?.network?.oscControlPort || 57120;
          pill.textContent = `🎹 MIDI/OSC :${ctrlPort}`;
        }, 2200);
      }
      return;
    }

    if (address === "/ui/midi/sources" && typeof args[0] === "string") {
      try {
        state.midiSources = JSON.parse(args[0]) || [];
        renderMidiSources();
    renderMidiTransportGrid();
    if ($("osc-io-modal") && !$("osc-io-modal").classList.contains("hidden")) {
      renderOscIoModal();
    }
    state.compare.dstDetails = {};
    if (isCompareVisible()) {
      renderCompareDestination();
      if (state.compare.dstIdx !== null) {
        sendCmd("/ui/cmd/cue/inspect", [state.compare.dstIdx]);
      }
      renderCompareDiff();
    }
      } catch (_) {}
      return;
    }

    if (address === "/ui/midi/learned" && args.length >= 2) {
      try {
        const cueIdx = Number(args[0]);
        const trig = JSON.parse(args[1]);
        if (!$("cue-edit-modal").classList.contains("hidden") && Number($("ce-idx").value) === cueIdx) {
          populateCueMidiFields(trig);
        }
      } catch (_) {}
      return;
    }

    if (address === "/ui/notify") {
      showToast(String(args[0] ?? "info"), translateBackend(args[1] ?? ""));
    }
  }

  function updateConnectionBadge() {
    $("conn-dot").classList.toggle("online", state.connected);
    const lbl = $("conn-label");
    lbl.classList.toggle("online", state.connected);
    lbl.textContent = state.connected ? t("online") : t("offline");
  }

  function updateUdpRateDisplay() {
    const pill = $("udp-rate-pill");
    const r = state.udpTotalRate;
    pill.textContent = `UDP ${r} msg/s`;
    pill.classList.toggle("warn", r >= 120 && r < 250);
    pill.classList.toggle("high", r >= 250);
    if ($("svg-val-osc")) $("svg-val-osc").textContent = `${r} msg/s`;
    if (state.snapshot?.oscStats && $("osc-stats-line")) {
      const s = state.snapshot.oscStats;
      $("osc-stats-line").textContent = t("oscStatsFmt", {
        rate: r,
        rt: s.sentContinuous,
        prio: s.sentPriority,
        filt: s.droppedRate + s.droppedDeadband,
      });
    }
  }

  // =========================================================================
  // Authoritative Snapshot Rendering
  // =========================================================================

  function renderSnapshotUI() {
    const snap = state.snapshot;
    if (!snap) return;

    const fname = snap.filePath ? snap.filePath.split("/").pop() : t("notSaved");
    const pName = !snap.projectName || snap.projectName === "Nouveau Projet" ? t("newProject") : snap.projectName;
    const dirtyMark = snap.dirtyFile ? " ●" : "";
    $("project-name").textContent = `${pName} (${fname})${dirtyMark}`;
    $("project-name").classList.toggle("is-dirty", !!snap.dirtyFile);
    $("sr-readout").textContent = `${((snap.sampleRate || 48000) / 1000).toFixed(1)} kHz · ${snap.maxPhysicalInputs || 16} in`;

    // Global Mute OSC kill-switch state
    const muteBtn = $("btn-osc-mute");
    if (muteBtn) {
      const muted = !!snap.oscMuted;
      muteBtn.classList.toggle("is-muted", muted);
      muteBtn.textContent = muted ? t("btnOscMuted") : t("btnOscMute");
    }

    // Dirty Cue / Dirty File visual cues on Capture & Save buttons
    if ($("btn-cue-capture")) {
      $("btn-cue-capture").classList.toggle("is-dirty-btn", !!snap.dirtyCue && (snap.cues?.length || 0) > 0);
    }
    if ($("btn-cuelist-save")) {
      $("btn-cuelist-save").classList.toggle("is-dirty-btn", !!snap.dirtyFile);
    }

    // Sync direct Cuelist MIDI Learn button (learns on active or first Cue)
    const activeLearnBtn = $("btn-midi-learn-active");
    if (activeLearnBtn) {
      const hasCues = (snap.cues?.length || 0) > 0;
      const learningIdx = Number(snap.midiLearningCue ?? -1);
      activeLearnBtn.disabled = !hasCues;
      activeLearnBtn.classList.toggle("is-learning", learningIdx >= 0);
      activeLearnBtn.textContent = learningIdx >= 0
        ? t("btnMidiLearning")
        : t("btnMidiLearnActive");
    }
    renderMidiSources();
    renderMidiTransportGrid();
    if ($("osc-io-modal") && !$("osc-io-modal").classList.contains("hidden")) {
      renderOscIoModal();
    }
    state.compare.dstDetails = {};
    if (isCompareVisible()) {
      renderCompareDestination();
      if (state.compare.dstIdx !== null) {
        sendCmd("/ui/cmd/cue/inspect", [state.compare.dstIdx]);
      }
      renderCompareDiff();
    }

    // Safety banner whenever ANY strip is running an internal test / simulation file
    const simStrips = (snap.channels || []).filter((c) => c.testSource);
    const testBanner = $("test-active-banner");
    if (testBanner) {
      testBanner.classList.toggle("hidden", simStrips.length === 0);
      if (simStrips.length > 0 && $("test-active-banner-text")) {
        const listStr = simStrips.map((c) => {
          const sel = String(c.testSourceSel || "0");
          const lbl = sel.startsWith("file:") ? sel.slice(5) : `Test #${sel}`;
          return `${t("stripWord")} ${c.ch} (${lbl})`;
        }).join(", ");
        $("test-active-banner-text").textContent = t("testBannerFmt", { list: listStr });
      }
    }

    // Sync MIDI Learn button visual state if Cue Editor modal is open
    const mlBtn = $("btn-ce-midi-learn");
    if (mlBtn && !$("cue-edit-modal").classList.contains("hidden")) {
      const editingIdx = Number($("ce-idx").value);
      const isLearning = Number(snap.midiLearningCue ?? -1) === editingIdx;
      mlBtn.classList.toggle("is-learning", isLearning);
      mlBtn.textContent = isLearning ? t("btnMidiLearning") : t("btnMidiLearn");
    }

    const activeCue =
      snap.currentCueIndex !== null && snap.currentCueIndex !== undefined
        ? snap.cues[snap.currentCueIndex]
        : null;
    $("active-cue-label").textContent = activeCue ? activeCue.name : t("none");
    $("cue-details").textContent = activeCue
      ? `fade ${activeCue.fadeTime ?? 0}s${activeCue.autoFollowSec ? " · auto " + activeCue.autoFollowSec + "s" : ""}${activeCue.audioTriggers?.length ? " · " + activeCue.audioTriggers.length + " " + t("audioTrigUnit") : ""}`
      : "";

    const nextCue = state.nextCueIdx !== null && snap.cues?.[state.nextCueIdx] ? snap.cues[state.nextCueIdx] : null;
    if ($("next-cue-label")) $("next-cue-label").textContent = nextCue ? nextCue.name : "—";

    renderCuelist(snap.cues || [], snap.currentCueIndex ?? null);
    renderShowMeters(snap.channels || []);
    renderStripTabs(snap.channels || []);
    renderFocusedStrip();
    renderTargetsBar(snap.targets || []);
    renderRoutesTable(snap.routes || []);
    updateUdpRateDisplay();
  }

  function renderCuelist(cues, activeIdx) {
    $("cue-count-badge").textContent = `${cues.length} Cue${cues.length > 1 ? "s" : ""}`;
    const list = $("cuelist-items");
    list.innerHTML = "";

    if (!cues.length) {
      list.innerHTML = `<div class="cuelist-empty">${t("cuelistEmptyHtml")}</div>`;
      state.lastActiveCueIdx = null;
      return;
    }

    let activeRowEl = null;
    let nextRowEl = null;

    cues.forEach((cue, idx) => {
      const isActive = idx === activeIdx;
      const isNext = idx === state.nextCueIdx && !isActive;
      const row = document.createElement("div");
      row.className = "cue-row";
      if (isActive) { row.classList.add("active"); activeRowEl = row; }
      if (isNext) { row.classList.add("next-cue"); nextRowEl = row; }

      const metaParts = [`fade ${cue.fadeTime ?? 0}s`];
      if (cue.autoFollowSec) metaParts.push(`auto ${cue.autoFollowSec}s`);
      if (cue.audioTriggers?.length) metaParts.push(`⚡${cue.audioTriggers.length}`);
      if (cue.midiTrigger && typeof cue.midiTrigger === "object") {
        const mt = cue.midiTrigger;
        const mLbl = mt.type === "cc" ? `CC ${mt.cc}` : mt.type === "program" ? `PC ${mt.program}` : `Note ${mt.note}`;
        metaParts.push(`🎹 ${mLbl}`);
      }

      const pillHtml = isActive
        ? `<span class="cue-state-pill pill-active">${t("pillActive")}</span>`
        : isNext
        ? `<span class="cue-state-pill pill-next">${t("pillNext")}</span>`
        : "";

      row.innerHTML = `
        <div class="cue-num">${idx + 1}</div>
        <div>
          <div class="cue-row-title">${cue.name || cue.id}${pillHtml}</div>
          <div class="cue-row-meta">${metaParts.join(" · ")}</div>
        </div>
      `;

      const btns = document.createElement("div");
      btns.className = "cue-row-btns";

      const upBtn = document.createElement("button");
      upBtn.className = "btn btn-xs cue-edit-btn";
      upBtn.textContent = "↑";
      upBtn.title = t("tipCueUp");
      upBtn.disabled = idx === 0;
      upBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        if (idx > 0) sendCmd("/ui/cmd/cue/move", [idx, idx - 1]);
      });

      const dnBtn = document.createElement("button");
      dnBtn.className = "btn btn-xs cue-edit-btn";
      dnBtn.textContent = "↓";
      dnBtn.title = t("tipCueDown");
      dnBtn.disabled = idx >= cues.length - 1;
      dnBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        if (idx < cues.length - 1) sendCmd("/ui/cmd/cue/move", [idx, idx + 1]);
      });

      const dupBtn = document.createElement("button");
      dupBtn.className = "btn btn-xs cue-edit-btn";
      dupBtn.textContent = "⧉";
      dupBtn.title = t("tipCueDup");
      dupBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        sendCmd("/ui/cmd/cue/duplicate", [idx]);
      });

      const editBtn = document.createElement("button");
      editBtn.className = "btn btn-xs cue-edit-btn";
      editBtn.textContent = "✎";
      editBtn.title = t("tipCueEdit");
      editBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        openCueEditModal(idx, cue);
      });

      const goBtn = document.createElement("button");
      goBtn.className = `btn btn-xs ${isActive ? "is-on" : ""}`;
      goBtn.textContent = isActive ? "ON" : "GO";
      goBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        goCue(idx);
      });

      const delBtn = document.createElement("button");
      delBtn.className = "btn btn-xs cue-edit-btn";
      delBtn.textContent = "✕";
      delBtn.title = t("tipCueDel");
      delBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        if (window.confirm(t("confirmDeleteCue", { name: cue.name || cue.id }))) {
          sendCmd("/ui/cmd/cue/delete", [idx]);
        }
      });

      btns.appendChild(upBtn);
      btns.appendChild(dnBtn);
      btns.appendChild(dupBtn);
      btns.appendChild(editBtn);
      btns.appendChild(goBtn);
      btns.appendChild(delBtn);
      row.appendChild(btns);

      // Single click queues this Cue as NEXT (yellow); double-click fires GO immediately
      row.addEventListener("click", () => {
        state.nextCueIdx = idx;
        if ($("next-cue-label")) $("next-cue-label").textContent = cue.name || cue.id;
        renderCuelist(cues, activeIdx);
      });
      row.addEventListener("dblclick", () => {
        goCue(idx);
      });
      list.appendChild(row);
    });

    // Auto-scroll the 4-cue viewport smoothly in Show mode as Active Cue advances
    if (activeIdx !== state.lastActiveCueIdx) {
      state.lastActiveCueIdx = activeIdx;
      const focusEl = activeRowEl || nextRowEl;
      if (focusEl && state.workspaceMode === "show") {
        requestAnimationFrame(() => {
          const targetTop = Math.max(0, focusEl.offsetTop - Math.round((list.clientHeight - focusEl.offsetHeight) / 3));
          list.scrollTo({ top: targetTop, behavior: "smooth" });
        });
      }
    }
  }

  function renderShowMeters(channels) {
    const wrap = $("show-meters-row");
    if (!wrap) return;
    wrap.innerHTML = "";
    const activeChs = channels.filter((c) => c.active);
    const list = activeChs.length ? activeChs : channels.slice(0, 1);
    list.forEach((c) => {
      const chip = document.createElement("div");
      chip.className = "show-meter-chip";
      chip.innerHTML = `
        <div class="sm-top">
          <strong>${formatStripDisplayName(c)}</strong>
          <span class="ch-onset-led" id="sm-led-${c.ch}"></span>
        </div>
        <div class="ch-meter-track"><div class="ch-meter-fill" id="sm-fill-${c.ch}"></div></div>
      `;
      wrap.appendChild(chip);
    });
  }

  function formatTestBadge(c) {
    if (!c || !c.testSource) return "";
    const sel = String(c.testSourceSel || "0");
    if (sel.startsWith("file:")) {
      const base = sel.slice(5).replace(/\.[^.]+$/, "");
      return `🎵 ${base.length > 14 ? base.slice(0, 13) + "…" : base}`;
    }
    return "🧪 Test";
  }

  function stripCustomLabel(c) {
    const raw = String(c?.name || "").trim();
    if (!raw || /^(Tranche|Strip|Ch|Canal)\s+\d+$/i.test(raw)) return "";
    return raw;
  }

  function renderStripTabs(channels) {
    const grid = $("strip-rack-grid");
    if (!grid) return;

    const activeCount = channels.filter((c) => c.active).length;
    const badge = $("strips-active-badge");
    if (badge) badge.textContent = `${activeCount} / ${channels.length}`;

    const isAll = state.stripsViewMode === "all";
    if ($("btn-strips-active")) $("btn-strips-active").classList.toggle("is-on", !isAll);
    if ($("btn-strips-all")) $("btn-strips-all").classList.toggle("is-on", isAll);
    grid.classList.toggle("compact-active", !isAll);

    const visible = isAll
      ? channels
      : channels.filter((c) => c.active || c.ch === state.focusCh);

    const maxIn = state.snapshot?.maxPhysicalInputs || 16;
    const shortPrefix = state.lang === "en" ? "S" : "T";

    grid.innerHTML = "";
    visible.forEach((c) => {
      const isFocused = c.ch === state.focusCh;
      const hwBus = Number(c.hwBus || c.ch);
      const customName = stripCustomLabel(c);
      const simBadge = formatTestBadge(c);

      const card = document.createElement("div");
      card.id = `strip-card-${c.ch}`;
      card.className = `strip-card${c.active ? " is-active" : ""}${isFocused ? " is-focused" : ""}${c.testSource ? " is-sim" : ""}`;
      card.title = t("tipStripCard");

      // Row 1: Signal LED + Strip ID/Name + Onset LED + Dedicated ON/OFF power pill
      const top = document.createElement("div");
      top.className = "sc-top";

      const sigLed = document.createElement("span");
      sigLed.id = `sc-sig-${c.ch}`;
      sigLed.className = `sc-sig-led${c.testSource ? " is-sim" : ""}`;

      const numEl = document.createElement("span");
      numEl.className = "sc-num";
      numEl.textContent = `${shortPrefix}${c.ch}`;

      const nameEl = document.createElement("span");
      nameEl.className = "sc-name";
      nameEl.textContent = customName || `In ${hwBus}`;
      nameEl.title = customName || formatStripDisplayName(c);

      const onsetLed = document.createElement("span");
      onsetLed.id = `sc-onset-${c.ch}`;
      onsetLed.className = "ch-onset-led sc-onset";
      onsetLed.title = t("tipOnsetLed");

      const pwrBtn = document.createElement("button");
      pwrBtn.type = "button";
      pwrBtn.className = `sc-power-btn${c.active ? " is-on" : ""}`;
      pwrBtn.textContent = c.active ? "ON" : "OFF";
      pwrBtn.title = t("tipStripPower");
      pwrBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        const turningOn = !c.active;
        sendCmd("/ui/cmd/dsp/channel", [c.ch, turningOn ? 1 : 0]);
        if (turningOn) {
          state.focusCh = c.ch;
          clearScope();
          sendCmd("/ui/cmd/focus", [c.ch]);
        }
      });

      top.appendChild(sigLed);
      top.appendChild(numEl);
      top.appendChild(nameEl);
      top.appendChild(onsetLed);
      top.appendChild(pwrBtn);

      // Row 2: Live VU-Meter bar + dB readout (active analysis meter OR live hardware input preview when OFF)
      const meterRow = document.createElement("div");
      meterRow.className = "sc-meter-row";
      meterRow.innerHTML = `
        <div class="sc-meter-track"><div class="sc-meter-fill${c.active ? "" : " is-preview"}" id="sc-fill-${c.ch}"></div></div>
        <span class="sc-db" id="sc-db-${c.ch}">-∞</span>
      `;

      // Row 3: Direct 1-click physical input selector (or amber simulation badge when test player is active)
      const patchRow = document.createElement("div");
      patchRow.className = "sc-patch-row";
      if (simBadge) {
        const sb = document.createElement("span");
        sb.className = "sc-sim-badge";
        sb.textContent = simBadge;
        patchRow.appendChild(sb);
      } else {
        const sel = document.createElement("select");
        sel.className = "sc-in-select";
        sel.title = t("tipStripInlineIn");
        for (let i = 1; i <= maxIn; i++) {
          const opt = document.createElement("option");
          opt.value = String(i);
          opt.textContent = `In ${i}`;
          if (i === hwBus) opt.selected = true;
          sel.appendChild(opt);
        }
        sel.addEventListener("click", (e) => e.stopPropagation());
        sel.addEventListener("change", (e) => {
          e.stopPropagation();
          const newIn = Number(e.target.value);
          sendCmd("/ui/cmd/channel/hwbus", [c.ch, newIn]);
          // Focus this strip too so Step 1 stays visually aligned
          if (state.focusCh !== c.ch) {
            state.focusCh = c.ch;
            clearScope();
            sendCmd("/ui/cmd/focus", [c.ch]);
          }
        });
        patchRow.appendChild(sel);
      }

      card.appendChild(top);
      card.appendChild(meterRow);
      card.appendChild(patchRow);

      // Clicking card ALWAYS selects/focuses strip for editing (never accidentally toggles DSP off!)
      card.addEventListener("click", () => {
        if (state.focusCh !== c.ch) {
          state.focusCh = c.ch;
          clearScope();
          sendCmd("/ui/cmd/focus", [c.ch]);
          renderSnapshotUI();
        }
      });

      grid.appendChild(card);
    });

    if (!isAll && visible.length < channels.length) {
      const addBtn = document.createElement("button");
      addBtn.type = "button";
      addBtn.className = "strip-add-card";
      addBtn.textContent = t("btnAddStripCard");
      addBtn.addEventListener("click", () => {
        state.stripsViewMode = "all";
        localStorage.setItem("ad_strips_view", "all");
        renderStripTabs(state.snapshot?.channels || []);
      });
      grid.appendChild(addBtn);
    }
  }

  function renderFocusedStrip() {
    const fCh = getFocusedStrip();
    if (!fCh) return;

    $("focus-ch-num").textContent = String(fCh.ch);

    // Physical Input dropdown (1..maxPhysicalInputs, e.g. 1..18 UCX, 1..64 Dante, up to 128!)
    const maxIn = state.snapshot?.maxPhysicalInputs || 16;
    const hwSel = $("focus-hwbus");
    if (hwSel.options.length !== maxIn || hwSel.dataset.lang !== state.lang) {
      hwSel.innerHTML = "";
      for (let i = 1; i <= maxIn; i++) {
        const opt = document.createElement("option");
        opt.value = String(i);
        opt.textContent = `${t("physInputPrefix")} ${i}`;
        hwSel.appendChild(opt);
      }
      hwSel.dataset.lang = state.lang;
    }
    hwSel.value = String(fCh.hwBus || fCh.ch);

    const nameIn = $("focus-ch-name");
    if (document.activeElement !== nameIn) nameIn.value = formatStripDisplayName(fCh);

    const btnDsp = $("btn-focus-dsp");
    btnDsp.textContent = fCh.active ? t("stripOn") : t("stripBypass");
    btnDsp.classList.toggle("is-on", !!fCh.active);

    const btnTest = $("btn-test-source");
    btnTest.classList.toggle("is-on", !!fCh.testSource);
    btnTest.textContent = fCh.testSource ? t("testOn") : t("testOff");

    // Sync independent per-strip simulation selector (each strip 1..16 has its own player!)
    const testSel = $("test-mode-select");
    if (testSel) {
      const stripTestVal = String(fCh.testSourceSel ?? "0");
      if (Array.from(testSel.options).some((o) => o.value === stripTestVal)) {
        testSel.value = stripTestVal;
      }
      testSel.classList.toggle("is-sim-active", !!fCh.testSource);
    }

    const btnLearn = $("btn-learn");
    btnLearn.classList.toggle("is-learning", !!fCh.learning);
    btnLearn.textContent = fCh.learning
      ? `■ Stop Learn (${t("stripWord")} ${fCh.ch})`
      : `● Learn (${t("stripWord")} ${fCh.ch})`;

    // Analyses checkboxes & cards
    const an = fCh.analyses || { loudness: true, onset: true, pitch: true, spectral: true, mfccMel: false, meta: true, ml: false };
    ["loudness", "onset", "pitch", "spectral", "mfccMel", "meta", "ml"].forEach((k) => {
      const cb = $(`an-${k}`);
      const box = $(`abox-${k}`);
      const on = !!an[k];
      if (cb) cb.checked = on;
      if (box) {
        box.classList.toggle("enabled", on);
        box.classList.toggle("disabled", !on);
      }
    });
    $("params-onset").classList.toggle("hidden", !an.onset);
    if (!an.onset) {
      state.scope.onset.fill(0);
      state.scope.pendingOnset = false;
    }
    $("ro-mfcc").textContent = an.mfccMel ? "13 MFCC / 16 Mel" : "OFF";
    if ($("mfcc-canvas")) $("mfcc-canvas").classList.toggle("hidden", !an.mfccMel);
    if ($("meta-live-strip")) $("meta-live-strip").classList.toggle("hidden", !an.meta);
    if ($("ml-live-banner")) $("ml-live-banner").classList.toggle("hidden", !an.ml);
    if ($("params-ml")) $("params-ml").classList.toggle("hidden", !an.ml);
    if (!an.ml && $("ro-ml")) $("ro-ml").textContent = "OFF";

    syncParamSliders(fCh.params || {});
    updateOnsetModeVisibility();
    updateDynamicScopeLegend(an);
    updateBlockDiagram();
  }

  function renderAudioSamplesList() {
    const grp = $("test-files-optgroup");
    if (!grp) return;
    const prev = $("test-mode-select").value;
    grp.innerHTML = "";
    if (!state.audioSamples.length) {
      const opt = document.createElement("option");
      opt.value = "";
      opt.disabled = true;
      opt.textContent = t("noAudioSamplesOpt");
      grp.appendChild(opt);
    } else {
      state.audioSamples.forEach((fname) => {
        const opt = document.createElement("option");
        opt.value = `file:${fname}`;
        opt.textContent = `🎵 ${fname}`;
        grp.appendChild(opt);
      });
    }
    const fCh = getFocusedStrip();
    const wanted = String(fCh?.testSourceSel ?? prev ?? "0");
    if (wanted && Array.from($("test-mode-select").options).some((o) => o.value === wanted)) {
      $("test-mode-select").value = wanted;
    } else if (prev && Array.from($("test-mode-select").options).some((o) => o.value === prev)) {
      $("test-mode-select").value = prev;
    }
  }

  const DSP_PARAM_DEFAULTS = {
    onsetMode: 0, analysisGainDb: 0, hpfFreq: 40, hpfBypass: 0, lpfFreq: 18000, lpfBypass: 1,
    gateThreshDb: -90, gateHystDb: 3.0, gateAttackMs: 2.0, gateReleaseMs: 80,
    replyRate: 50,
    slideAttackMs: 5.0, slideDecayMs: 50, grainerGain: 4.0, grainerThresh: 40, grainerHyst: 2.0,
    ampOnThresh: 6.0, ampOffThresh: 3.0, ampFloor: -60, ampHpf: 85,
    ampFastUp: 10, ampFastDown: 200, ampSlowUp: 500, ampSlowDown: 500,
    onsetMetric: 2, specThresh: 0.5, specFilterSize: 5, specMinSlice: 10, specFrameDelta: 0,
    antibisMs: 150, proba: 100, onsetUseGate: 0,
    pitchAlgo: 2, pitchMinFreq: 20, pitchMaxFreq: 10000, snapshotDelayMs: 15,
    noveltyAlgo: 0, specMinFreq: 20, specMaxFreq: 20000,
    mfccMinFreq: 20, mfccMaxFreq: 20000, mfccStartCoeff: 1, melScale: 0,
  };

  function formatDspParam(k, val) {
    const n = Number(val);
    if (k === "specThresh") return n.toFixed(2);
    if (["grainerGain", "analysisGainDb", "gateHystDb", "gateAttackMs", "slideAttackMs", "grainerHyst", "ampOnThresh", "ampOffThresh"].includes(k)) {
      return n.toFixed(1);
    }
    return n.toFixed(0);
  }

  function syncParamSliders(params) {
    Object.keys(DSP_PARAM_DEFAULTS).forEach((k) => {
      const el = $(`param-${k}`);
      if (!el || document.activeElement === el) return;
      const val = params[k] !== undefined ? params[k] : DSP_PARAM_DEFAULTS[k];
      if (el.type === "checkbox") {
        el.checked = Number(val) > 0.5;
      } else {
        el.value = String(val);
      }
      const vEl = $(`val-${k}`);
      if (vEl) vEl.textContent = formatDspParam(k, val);
    });
  }

  function updateOnsetModeVisibility() {
    const m = Number($("param-onsetMode")?.value || 0);
    document.querySelectorAll(".onset-m0").forEach((el) => el.classList.toggle("hidden", m !== 0));
    document.querySelectorAll(".onset-m1").forEach((el) => el.classList.toggle("hidden", m !== 1));
    document.querySelectorAll(".onset-m2").forEach((el) => el.classList.toggle("hidden", m !== 2));
  }

  function updateDynamicScopeLegend(an) {
    const leg = $("scope-legend");
    const items = [];
    if (an.loudness) items.push(`<span style="color:var(--accent)">${t("legVolume")}</span>`);
    if (an.onset) items.push(`<span style="color:var(--green)">${t("legEnv")}</span>`, `<span style="color:var(--rose)">${t("legOnset")}</span>`);
    if (an.pitch) items.push(`<span style="color:var(--violet)">${t("legPitch")}</span>`);
    if (an.spectral) items.push(`<span style="color:var(--amber)">${t("legCentroid")}</span>`);
    if (an.meta) items.push(`<span style="color:#f472b6">${t("legMetaTrend")}</span>`);
    if (an.mfccMel) items.push(`<span style="color:var(--green)">MFCC / Mel</span>`);
    leg.innerHTML = items.length ? items.join("") : `<span style="color:var(--muted)">${t("legNone")}</span>`;
  }

  function renderTargetsBar(targets) {
    const wrap = $("targets-bar");
    wrap.innerHTML = "";
    targets.forEach((tg) => {
      const chip = document.createElement("div");
      chip.className = `target-chip ${tg.enabled ? "is-active" : "off"}`;
      const pLbl = presetDisplayLabel(tg.appPreset);

      const toggleBtn = document.createElement("button");
      toggleBtn.className = `btn btn-xs ${tg.enabled ? "is-on" : ""}`;
      toggleBtn.textContent = tg.enabled ? "ON" : "OFF";
      toggleBtn.title = t("tipTargetToggle");
      toggleBtn.addEventListener("click", () => sendCmd("/ui/cmd/target/enable", [tg.id, tg.enabled ? 0 : 1]));

      const info = document.createElement("span");
      info.style.display = "inline-flex";
      info.style.alignItems = "center";
      info.style.gap = "5px";
      info.innerHTML = `
        <strong>${tg.id}</strong>
        <span class="preset-tag">${pLbl}</span>
        <span style="color:var(--muted)">${tg.host}:${tg.port}</span>
      `;

      const editBtn = document.createElement("button");
      editBtn.className = "btn btn-xs";
      editBtn.textContent = "✎";
      editBtn.title = t("tipTargetEdit");
      editBtn.addEventListener("click", () => openTargetModal(tg));

      chip.appendChild(toggleBtn);
      chip.appendChild(info);
      chip.appendChild(editBtn);
      wrap.appendChild(chip);
    });
  }

  function renderRoutesTable(routes) {
    const tbl = $("all-routes-table");
    tbl.innerHTML = "";
    if (!routes.length) {
      tbl.innerHTML = `<div class="panel-hint" style="padding:6px;">${t("noRoutesHint")}</div>`;
      return;
    }
    routes.forEach((r) => {
      const row = document.createElement("div");
      row.className = `route-row ${r.gate ? "open" : ""}`;
      const gBtn = document.createElement("button");
      gBtn.className = `btn btn-xs ${r.gate ? "is-on" : ""}`;
      gBtn.textContent = r.gate ? "ON" : "OFF";
      gBtn.title = t("tipOscGate");
      gBtn.addEventListener("click", () => sendCmd("/ui/cmd/gate", [r.id, r.gate ? 0 : 1]));

      const srcLabel = sourceLabel(r.source);
      const isOnset = r.mode === "onset" || r.source === "onset";
      const behTag = isOnset
        ? (r.onsetBehavior === "pulse" ? ` · Gate ${Math.round(r.pulseMs ?? 50)}ms` : r.onsetBehavior === "toggle" ? " · Toggle" : " · Bang 1")
        : "";
      const modeLabel = isOnset ? t("modeOnset") : r.mode === "snapshot" ? t("modeSnap") : t("modeRt");
      const chObj = state.snapshot?.channels?.find((c) => c.ch === r.ch);
      const modKey = analysisModuleForSource(r.source);
      let pauseBadge = "";
      if (r.gate && chObj) {
        if (!chObj.active) pauseBadge = `<span class="route-pause-badge">${t("badgeStripPaused")}</span>`;
        else if (chObj.analyses && chObj.analyses[modKey] === false) pauseBadge = `<span class="route-pause-badge">${t("badgeAnalysisPaused")}</span>`;
      }
      const info = document.createElement("div");
      info.innerHTML = `
        <div class="route-addr">${r.address}${pauseBadge}</div>
        <div class="route-sub">${t("stripWord")} ${r.ch} · ${srcLabel} (${modeLabel}${behTag}) → <strong>${r.target}</strong> ${isOnset ? "" : (r.raw ? "· " + t("rawUnit") : `· [${Number(r.outMin).toFixed(1)}..${Number(r.outMax).toFixed(1)}]`)}</div>
      `;

      const editBtn = document.createElement("button");
      editBtn.className = "btn btn-xs";
      editBtn.textContent = "✎";
      editBtn.addEventListener("click", () => openRouteModal(r));

      row.appendChild(gBtn);
      row.appendChild(info);
      row.appendChild(editBtn);
      tbl.appendChild(row);
    });
  }

  function renderCuelistFiles() {
    const wrap = $("cuelist-files-list");
    wrap.innerHTML = "";
    if (!state.cuelistFiles.length) {
      wrap.innerHTML = `<div class="panel-hint">${t("noFilesHint")}</div>`;
      return;
    }
    const activeBase = state.snapshot?.filePath ? state.snapshot.filePath.split("/").pop() : "";
    state.cuelistFiles.forEach((fname) => {
      const row = document.createElement("div");
      row.className = "file-row";
      const nameWrap = document.createElement("span");
      nameWrap.className = "file-row-name";
      nameWrap.textContent = fname;
      if (fname === activeBase) {
        const tag = document.createElement("span");
        tag.className = "badge";
        tag.style.marginLeft = "6px";
        tag.textContent = "active";
        nameWrap.appendChild(tag);
      }
      row.appendChild(nameWrap);

      const actions = document.createElement("div");
      actions.className = "file-row-actions";

      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "btn btn-accent btn-xs";
      btn.textContent = t("btnLoadFile");
      btn.addEventListener("click", () => {
        sendCmd("/ui/cmd/cuelist/load", [fname]);
        $("load-modal").classList.add("hidden");
      });

      const trashBtn = document.createElement("button");
      trashBtn.type = "button";
      trashBtn.className = "btn btn-danger-soft btn-xs edit-only";
      trashBtn.textContent = "🗑";
      trashBtn.title = t("tipTrashFile");
      trashBtn.addEventListener("click", () => {
        if (window.confirm(t("confirmTrashFile", { file: fname }))) {
          sendCmd("/ui/cmd/cuelist/trash", [fname]);
        }
      });

      actions.appendChild(btn);
      actions.appendChild(trashBtn);
      row.appendChild(actions);
      wrap.appendChild(row);
    });
  }

  // =========================================================================
  // Machine Audio & Network Setup (No Audio Out, AoIP vs Data Separation)
  // =========================================================================

  function renderMachineSetup() {
    const info = state.machineInfo;
    if (!info) return;
    const cfg = info.config || {};
    const audio = cfg.audio || {};
    const net = cfg.network || {};

    $("in-dev-readout").textContent = `${t("audioPrefix")}: ${audio.inDevice || t("audioDefault")}`;

    const selIn = $("cfg-inDevice");
    selIn.innerHTML = "";
    const defOpt = document.createElement("option");
    defOpt.value = "";
    defOpt.textContent = t("optDefaultSys");
    selIn.appendChild(defOpt);
    (info.inDevices || []).forEach((name) => {
      const opt = document.createElement("option");
      opt.value = name;
      opt.textContent = name;
      selIn.appendChild(opt);
    });
    if (audio.inDevice && !(info.inDevices || []).includes(audio.inDevice)) {
      const m = document.createElement("option");
      m.value = audio.inDevice;
      m.textContent = `${audio.inDevice} ${t("optDisconnected")}`;
      selIn.appendChild(m);
    }
    selIn.value = audio.inDevice || "";
    $("cfg-numInputs").value = String(audio.numInputBusChannels ?? 16);
    $("cfg-sampleRate").value = String(audio.sampleRate ?? 0);
    $("cfg-bufferSize").value = String(audio.hardwareBufferSize ?? 512);

    // Network interfaces table & AoIP vs Data dropdowns
    const ifaces = info.networkInterfaces || [];
    const aoipSel = $("cfg-aoipInterface");
    const dataSel = $("cfg-oscInterface");
    aoipSel.innerHTML = `<option value="">${t("optNoAoip")}</option>`;
    dataSel.innerHTML = "";

    ifaces.forEach((ni) => {
      const label = `${ni.id} — ${ni.label} (${ni.ip} · bc ${ni.broadcast})`;
      const o1 = document.createElement("option");
      o1.value = ni.id;
      o1.textContent = label;
      aoipSel.appendChild(o1);

      const o2 = document.createElement("option");
      o2.value = ni.id;
      o2.textContent = label;
      dataSel.appendChild(o2);
    });
    aoipSel.value = net.aoipInterface || "";
    dataSel.value = net.oscInterface || "lo0";

    renderNetworkInterfacesTable(ifaces, aoipSel.value, dataSel.value);

    $("cfg-oscControlPort").value = String(net.oscControlPort ?? 57120);
    $("cfg-webHost").value = net.webHost || "127.0.0.1";
    $("cfg-broadcastEnabled").checked = !!net.broadcastEnabled;

    // Target host/port overrides
    const ovWrap = $("cfg-targets-overrides");
    ovWrap.innerHTML = "";
    const targets = state.snapshot?.targets || [];
    const overrides = net.targetOverrides || {};
    const targetIds = Array.from(new Set([...targets.map((tg) => tg.id), ...Object.keys(overrides)])).sort();

    targetIds.forEach((tid) => {
      const tCur = targets.find((tg) => tg.id === tid);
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
    checkAoipCollision();
  }

  function renderNetworkInterfacesTable(ifaces, aoipId, dataId) {
    const tbl = $("net-interfaces-table");
    tbl.innerHTML = "";
    ifaces.forEach((ni) => {
      const isAoip = aoipId && ni.id === aoipId;
      const isData = dataId && ni.id === dataId;
      const badgeClass = isAoip ? "role-aoip" : isData ? "role-data" : "role-idle";
      const badgeTxt = isAoip && isData ? t("roleConflict") : isAoip ? "AoIP / DANTE" : isData ? "DATA OSC" : t("roleAvailable");
      const row = document.createElement("div");
      row.className = "iface-row";
      row.innerHTML = `
        <span><strong>${ni.id}</strong> (${ni.label}) · IP <code>${ni.ip}</code> · Broadcast <code>${ni.broadcast}</code></span>
        <span class="role-badge ${badgeClass}">${badgeTxt}</span>
      `;
      tbl.appendChild(row);
    });
  }

  function checkAoipCollision() {
    const warn = $("aoip-warning");
    const aoipId = $("cfg-aoipInterface")?.value;
    const dataId = $("cfg-oscInterface")?.value;
    if (!aoipId) {
      warn.classList.add("hidden");
      return;
    }
    const ifaces = state.machineInfo?.networkInterfaces || [];
    const aoipObj = ifaces.find((n) => n.id === aoipId);
    const msgs = [];
    if (aoipId === dataId) {
      msgs.push(t("warnSameIface", { id: aoipId }));
    }
    if (aoipObj) {
      const prefix = aoipObj.ip.split(".").slice(0, 3).join(".") + ".";
      document.querySelectorAll("#cfg-targets-overrides .ov-host").forEach((inp) => {
        if (inp.value.trim().startsWith(prefix)) {
          msgs.push(t("warnSameSubnet", { ip: inp.value.trim(), prefix, id: aoipId }));
        }
      });
    }
    if (msgs.length) {
      warn.textContent = "⚠ " + msgs.join(" ");
      warn.classList.remove("hidden");
    } else {
      warn.classList.add("hidden");
    }
  }

  // =========================================================================
  // Modals: Dynamic Route & Target Editors
  // =========================================================================

  function populateRouteDropdowns() {
    const chSel = $("rt-ch");
    chSel.innerHTML = "";
    for (let i = 1; i <= NUM_STRIPS; i++) {
      const c = state.snapshot?.channels?.find((x) => x.ch === i);
      const opt = document.createElement("option");
      opt.value = String(i);
      const disp = c ? formatStripDisplayName(c) : `${t("stripWord")} ${i}`;
      opt.textContent = `${t("stripWord")} ${i} — ${disp} (In ${c?.hwBus || i})`;
      chSel.appendChild(opt);
    }
    const tgSel = $("rt-target");
    tgSel.innerHTML = "";
    (state.snapshot?.targets || []).forEach((tg) => {
      const preset = presetDisplayLabel(tg.appPreset);
      const opt = document.createElement("option");
      opt.value = tg.id;
      opt.textContent = `${tg.id} (${preset} — ${tg.host}:${tg.port})`;
      tgSel.appendChild(opt);
    });
  }

  function autoGenerateRouteAddress() {
    const ch = Number($("rt-ch").value || 1);
    const source = $("rt-source").value || "loudnessDb";
    const mode = $("rt-mode").value || "rt";
    const tid = $("rt-target").value;
    const tObj = (state.snapshot?.targets || []).find((tg) => tg.id === tid);
    const presetKey = tObj?.appPreset || "custom";
    $("rt-address").value = (APP_PRESETS[presetKey] || APP_PRESETS.custom).addressFor(ch, source, mode);
  }

  function updateRouteModalHints() {
    const isOnset = $("rt-source").value === "onset" || $("rt-mode").value === "onset";
    $("rt-onset-opts").classList.toggle("hidden", !isOnset);
    $("rt-pulseMs-wrap").classList.toggle("hidden", !isOnset || $("rt-onsetBehavior").value !== "pulse");

    const warn = $("rt-analysis-warn");
    const ch = Number($("rt-ch").value || 1);
    const chObj = state.snapshot?.channels?.find((c) => c.ch === ch);
    const modKey = analysisModuleForSource($("rt-source").value);
    const modTitleKey = {
      loudness: "grp1Loud", onset: "grp2Onset", pitch: "grp3Pitch",
      spectral: "grp4Spectral", mfccMel: "grp5Mfcc", meta: "grp6Meta", ml: "grp8Ml",
    }[modKey];
    if (chObj && !chObj.active) {
      warn.textContent = t("rtWarnStripOff", { ch });
      warn.classList.remove("hidden");
    } else if (chObj && chObj.analyses && chObj.analyses[modKey] === false) {
      warn.textContent = t("rtWarnAnalysisOff", { ch, mod: t(modTitleKey) });
      warn.classList.remove("hidden");
    } else {
      warn.classList.add("hidden");
    }
  }

  function openRouteModal(routeObj = null) {
    populateRouteDropdowns();
    const isEdit = !!routeObj;
    routeAddrManual = false;
    $("route-modal-title").textContent = isEdit ? `${t("routeEditPrefix")} ${routeObj.id}` : t("routeNewTitle");
    $("rt-id").value = isEdit ? routeObj.id : "";
    $("rt-ch").value = String(isEdit ? routeObj.ch : state.focusCh);
    if (isEdit && routeObj.target) $("rt-target").value = routeObj.target;
    $("rt-source").value = isEdit ? routeObj.source : "loudnessDb";
    $("rt-mode").value = isEdit ? routeObj.mode : "rt";
    $("rt-onsetBehavior").value = isEdit ? (routeObj.onsetBehavior || "bang") : "bang";
    $("rt-pulseMs").value = String(isEdit ? (routeObj.pulseMs ?? 50) : 50);
    $("rt-outMin").value = String(isEdit ? (routeObj.outMin ?? 0) : 0);
    $("rt-outMax").value = String(isEdit ? (routeObj.outMax ?? 1) : 1);
    $("rt-raw").checked = isEdit ? !!routeObj.raw : false;
    $("rt-gate").checked = isEdit ? !!routeObj.gate : true;
    $("btn-rt-delete").classList.toggle("hidden", !isEdit);
    if (isEdit) $("rt-address").value = routeObj.address;
    else autoGenerateRouteAddress();
    updateRouteModalHints();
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
    $("btn-tg-delete").classList.toggle("hidden", !isEdit);
    $("target-modal").classList.remove("hidden");
  }

  // =========================================================================
  // Fade Progress Bar, Conditioning Drawer, Live OSC Monitor & Visual Cue Editor
  // =========================================================================

  function updateFadeProgress(p01) {
    const track = $("fade-bar-track");
    const fill = $("fade-bar-fill");
    if (!track || !fill) return;
    clearTimeout(state.fadeHideTimer);
    const pct = clamp01(p01) * 100;
    track.classList.remove("hidden");
    fill.style.width = `${pct.toFixed(1)}%`;
    if (p01 >= 0.999) {
      state.fadeHideTimer = setTimeout(() => {
        track.classList.add("hidden");
        fill.style.width = "0%";
      }, 280);
    }
  }

  function renderCondDrawer() {
    const cs = state.condState;
    if (!cs || !cs.descriptors) return;
    const descKey = $("cond-desc").value || "loudnessDb";
    const d = cs.descriptors[descKey];
    if (d) {
      $("cond-range-ro").textContent = `[${Number(d.inMin).toFixed(1)} .. ${Number(d.inMax).toFixed(1)}]`;
      if ($("cond-inMin") && document.activeElement !== $("cond-inMin")) $("cond-inMin").value = Number(d.inMin).toFixed(1);
      if ($("cond-inMax") && document.activeElement !== $("cond-inMax")) $("cond-inMax").value = Number(d.inMax).toFixed(1);
      if (document.activeElement !== $("cond-curve")) $("cond-curve").value = d.curve || "lin";
      if (document.activeElement !== $("cond-median")) $("cond-median").value = String(d.medianSize ?? 1);
      if (document.activeElement !== $("cond-attack")) {
        $("cond-attack").value = String(Math.round(d.smoothAttackMs ?? 10));
        $("val-cond-attack").textContent = String(Math.round(d.smoothAttackMs ?? 10));
      }
      if (document.activeElement !== $("cond-release")) {
        $("cond-release").value = String(Math.round(d.smoothReleaseMs ?? 80));
        $("val-cond-release").textContent = String(Math.round(d.smoothReleaseMs ?? 80));
      }
      $("cond-invert").checked = !!d.invert;
    }
    const pConf = Number(cs.pitchConfThresh ?? 0.65);
    if (document.activeElement !== $("cond-pitchConf")) {
      $("cond-pitchConf").value = pConf.toFixed(2);
      $("val-cond-pitchConf").textContent = pConf.toFixed(2);
    }
    if ($("qcond-pitchConf") && document.activeElement !== $("qcond-pitchConf")) {
      $("qcond-pitchConf").value = pConf.toFixed(2);
      if ($("val-qcond-pitchConf")) $("val-qcond-pitchConf").textContent = pConf.toFixed(2);
    }

    // Sync quick conditioning sliders inside Step 3 analysis cards
    const quickPairs = [
      ["loudnessDb", "smoothAttackMs", "qcond-loudnessDb-smoothAttackMs", "val-cond-loud-att"],
      ["loudnessDb", "smoothReleaseMs", "qcond-loudnessDb-smoothReleaseMs", "val-cond-loud-rel"],
      ["pitchMidi", "smoothAttackMs", "qcond-pitchMidi-smoothAttackMs", "val-cond-pitch-att"],
      ["pitchMidi", "smoothReleaseMs", "qcond-pitchMidi-smoothReleaseMs", "val-cond-pitch-rel"],
      ["centroid", "smoothAttackMs", "qcond-centroid-smoothAttackMs", "val-cond-cent-att"],
      ["centroid", "smoothReleaseMs", "qcond-centroid-smoothReleaseMs", "val-cond-cent-rel"],
    ];
    quickPairs.forEach(([dk, pk, elId, vId]) => {
      const el = $(elId);
      const dd = cs.descriptors[dk];
      if (!el || !dd || document.activeElement === el) return;
      const v = Math.round(dd[pk] ?? 10);
      el.value = String(v);
      if ($(vId)) $(vId).textContent = String(v);
    });

    // Sync Meta-descriptor settings inside Step 3F
    const mc = cs.metaCfg;
    if (mc) {
      [
        ["phraseThreshDb", 0],
        ["phraseHoldSec", 1],
        ["densityWindowSec", 1],
        ["maxDensityHz", 0],
        ["slewMs", 0],
        ["history", 0],
        ["ctrlWindowSize", 0],
      ].forEach(([mk, dec]) => {
        const el = $(`meta-${mk}`);
        if (!el || mc[mk] === undefined || document.activeElement === el) return;
        const v = Number(mc[mk]);
        el.value = String(v);
        const ve = $(`val-meta-${mk}`);
        if (ve) ve.textContent = v.toFixed(dec);
      });
    }
  }

  function renderMlPanel() {
    const ms = state.mlState;
    if (!ms) return;
    const classes = ms.classes || [];
    const recIdx = Number(ms.recordingClassIdx ?? -1);

    // Sync config sliders
    [
      ["minLoudDb", 0, 1],
      ["smoothFrames", 0, 1],
      ["kNeighbors", 0, 1],
      ["minConf", 0, 100],
    ].forEach(([k, dec, scale]) => {
      const el = $(`ml-${k}`);
      if (!el || ms[k] === undefined || document.activeElement === el) return;
      const v = Number(ms[k]) * scale;
      el.value = String(v);
      const ve = $(`val-ml-${k}`);
      if (ve) ve.textContent = v.toFixed(dec);
    });

    // Rebuild live inline probability mini-bars in banner
    const inlineWrap = $("ml-probs-inline");
    if (inlineWrap) {
      inlineWrap.innerHTML = "";
      classes.forEach((cls, idx) => {
        const chip = document.createElement("div");
        chip.className = "ml-prob-mini";
        chip.innerHTML = `<span>${cls.name}</span><div class="ml-prob-bar"><div class="ml-prob-bar-fill" id="ml-inline-fill-${idx}"></div></div><span id="ml-inline-pct-${idx}">0%</span>`;
        inlineWrap.appendChild(chip);
      });
    }

    // Rebuild class rows list (skip rebuilding while typing inside a name input if same class count)
    const list = $("ml-classes-list");
    if (!list) return;
    const focusedNameIdx = document.activeElement?.dataset?.mlNameIdx;
    if (focusedNameIdx !== undefined && list.children.length === classes.length) {
      classes.forEach((cls, idx) => {
        const cntEl = $(`ml-cnt-${idx}`);
        if (cntEl) cntEl.textContent = `${cls.count} fr`;
      });
      return;
    }

    list.innerHTML = "";
    classes.forEach((cls, idx) => {
      const isRec = recIdx === idx;
      const row = document.createElement("div");
      row.className = `ml-class-row ${isRec ? "is-recording" : ""}`;
      row.id = `ml-row-${idx}`;

      const num = document.createElement("span");
      num.className = "ml-class-idx";
      num.textContent = `#${idx + 1}`;

      const nameIn = document.createElement("input");
      nameIn.type = "text";
      nameIn.className = "ml-class-name";
      nameIn.value = cls.name;
      nameIn.dataset.mlNameIdx = String(idx);
      nameIn.addEventListener("change", () => {
        const val = nameIn.value.trim() || `Classe ${idx + 1}`;
        sendCmd("/ui/cmd/ml/rename", [state.focusCh, idx, val]);
      });

      const cnt = document.createElement("span");
      cnt.className = "ml-class-cnt";
      cnt.id = `ml-cnt-${idx}`;
      cnt.textContent = `${cls.count} fr`;

      const probWrap = document.createElement("div");
      probWrap.className = "ml-class-prob-wrap";
      probWrap.innerHTML = `<div class="ml-prob-bar"><div class="ml-prob-bar-fill" id="ml-row-fill-${idx}"></div></div><span id="ml-row-pct-${idx}">0%</span>`;

      const btns = document.createElement("div");
      btns.className = "ml-class-btns";

      const recBtn = document.createElement("button");
      recBtn.type = "button";
      recBtn.className = `btn btn-xs ${isRec ? "is-learning" : "btn-warn"}`;
      recBtn.textContent = isRec ? t("mlBtnStopRec") : t("mlBtnRec");
      recBtn.dataset.tooltip = t("tipMlRec");
      recBtn.addEventListener("click", () => {
        sendCmd("/ui/cmd/ml/rec", [state.focusCh, isRec ? -1 : idx]);
      });

      const clrBtn = document.createElement("button");
      clrBtn.type = "button";
      clrBtn.className = "btn btn-xs";
      clrBtn.textContent = "↺";
      clrBtn.dataset.tooltip = t("tipMlClearClass");
      clrBtn.addEventListener("click", () => {
        sendCmd("/ui/cmd/ml/clear_class", [state.focusCh, idx]);
      });

      const delBtn = document.createElement("button");
      delBtn.type = "button";
      delBtn.className = "btn btn-xs";
      delBtn.textContent = "✕";
      delBtn.disabled = classes.length <= 2;
      delBtn.dataset.tooltip = t("tipMlDelClass");
      delBtn.addEventListener("click", () => {
        if (classes.length > 2) sendCmd("/ui/cmd/ml/remove_class", [state.focusCh, idx]);
      });

      btns.appendChild(recBtn);
      btns.appendChild(clrBtn);
      btns.appendChild(delBtn);

      row.appendChild(num);
      row.appendChild(nameIn);
      row.appendChild(cnt);
      row.appendChild(probWrap);
      row.appendChild(btns);
      list.appendChild(row);
    });

    if ($("btn-ml-add")) $("btn-ml-add").disabled = classes.length >= 6;
  }

  const OSC_PAGE_SIZE = 12;

  function updateOscMonButtonLabel() {
    const btn = $("btn-toggle-osc-mon");
    if (!btn) return;
    const base = t("btnToggleOscMon").replace(/\s*[▾▴]$/, "");
    btn.textContent = state.oscMonOpen ? `${base} ▴` : `${base} ▾`;
  }

  function appendOscLog(tid, addr, kind, argStr) {
    const nowMs = performance.now();
    const now = new Date();
    const ts = `${String(now.getHours()).padStart(2, "0")}:${String(now.getMinutes()).padStart(2, "0")}:${String(now.getSeconds()).padStart(2, "0")}`;
    state.oscTotalLogged += 1;

    // Always update live per-address table (1 fixed row per target+address)
    const key = `${tid}|${addr}`;
    const prev = state.oscTable[key];
    state.oscTable[key] = {
      tid, addr, kind, argStr, ts,
      count: (prev?.count || 0) + 1,
    };

    // Page mode (auto-clear every 12 lines, zero autoscroll, human-readable ~6/s max for RT; priority always immediate)
    const isPrio = kind !== "rt";
    if (isPrio || (nowMs - state.oscLastRtLogMs) >= 165) {
      if (!isPrio) state.oscLastRtLogMs = nowMs;
      if (state.oscPageLines.length >= OSC_PAGE_SIZE) {
        state.oscPageLines = [];
      }
      state.oscPageLines.push({ ts, tid, addr, kind, argStr });
    }

    if (state.oscMonOpen && (isPrio || (nowMs - state.oscLastRenderMs) >= 100)) {
      state.oscLastRenderMs = nowMs;
      renderOscMonitor();
    }
  }

  function renderOscMonitor() {
    const box = $("osc-monitor");
    if (!box) return;
    if (state.oscTotalLogged === 0) {
      const hasRoutes = (state.snapshot?.routes?.length || 0) > 0;
      box.innerHTML = `<div class="osc-mon-empty">${hasRoutes ? t("oscMonEmptyWaiting") : t("oscMonEmptyNoRoutes")}</div>`;
      return;
    }
    if (state.oscMonMode === "table") {
      const rows = Object.values(state.oscTable).sort((a, b) => a.addr.localeCompare(b.addr));
      box.innerHTML = rows
        .map((r) => `<div class="osc-table-row"><span class="osc-tg">${r.tid}</span><span class="osc-addr">${r.addr}</span><span class="osc-val">${r.argStr}</span><span class="osc-cnt">×${r.count}</span></div>`)
        .join("");
      return;
    }
    // Page mode: fixed 12-line page, fills top-to-bottom then auto-clears (NO autoscroll!)
    box.innerHTML = state.oscPageLines
      .map((l) => `<div class="osc-log-line"><span style="color:var(--muted)">${l.ts}</span> [<span class="osc-tg">${l.tid}</span>] <span class="osc-addr">${l.addr}</span> <span class="osc-val">${l.argStr}</span></div>`)
      .join("");
  }

  function parseCsvArgs(str) {
    const raw = (str || "").trim();
    if (!raw) return [];
    return raw.split(",").map((part) => {
      const s = part.trim();
      if (s === "true") return true;
      if (s === "false") return false;
      const n = Number(s);
      return s !== "" && Number.isFinite(n) ? n : s;
    });
  }

  function addOneShotRow(os = {}) {
    const wrap = $("ce-oneshots-list");
    const emptyHint = wrap.querySelector(".ce-empty-hint");
    if (emptyHint) emptyHint.remove();

    const row = document.createElement("div");
    row.className = "ce-os-row";

    const tgSel = document.createElement("select");
    tgSel.className = "ce-os-target";
    const targets = state.snapshot?.targets || [];
    if (!targets.length) {
      const o = document.createElement("option");
      o.value = "default";
      o.textContent = "default";
      tgSel.appendChild(o);
    } else {
      targets.forEach((tg) => {
        const o = document.createElement("option");
        o.value = tg.id;
        o.textContent = tg.id;
        tgSel.appendChild(o);
      });
    }
    if (os.target) tgSel.value = os.target;

    const addrIn = document.createElement("input");
    addrIn.type = "text";
    addrIn.className = "ce-os-addr";
    addrIn.placeholder = "/scene/load";
    addrIn.value = os.address || "";

    const argsIn = document.createElement("input");
    argsIn.type = "text";
    argsIn.className = "ce-os-args";
    argsIn.placeholder = "1, intro, 0.5";
    argsIn.value = Array.isArray(os.args) ? os.args.join(", ") : "";

    const delBtn = document.createElement("button");
    delBtn.type = "button";
    delBtn.className = "btn btn-xs btn-danger-soft";
    delBtn.textContent = "✕";
    delBtn.addEventListener("click", () => row.remove());

    row.appendChild(tgSel);
    row.appendChild(addrIn);
    row.appendChild(argsIn);
    row.appendChild(delBtn);
    wrap.appendChild(row);
  }

  function addTriggerRow(tr = {}) {
    const wrap = $("ce-triggers-list");
    const emptyHint = wrap.querySelector(".ce-empty-hint");
    if (emptyHint) emptyHint.remove();

    const row = document.createElement("div");
    row.className = "ce-tr-row";

    const chSel = document.createElement("select");
    chSel.className = "ce-tr-ch";
    for (let i = 1; i <= NUM_STRIPS; i++) {
      const o = document.createElement("option");
      o.value = String(i);
      o.textContent = `T${i}`;
      chSel.appendChild(o);
    }
    chSel.value = String(tr.ch || state.focusCh || 1);

    const metSel = document.createElement("select");
    metSel.className = "ce-tr-metric";
    [
      "musicalEnergy", "phraseActive", "silenceDuration", "phraseDuration", "dutyCycle",
      "rhythmicRegularity", "melodicContour", "pitchRange", "tonality", "timbreFlux",
      "ensembleVoices", "ensembleEnergy", "ensembleDensity",
      "mlClass", "mlConf", "mlProb0", "mlProb1", "mlProb2", "mlProb3",
      "speed", "onsetDensity", "loudnessDb", "centroid", "pitchMidi", "timeSinceOnset", "loudness_mean", "centroid_mean"
    ].forEach((m) => {
      const o = document.createElement("option");
      o.value = m;
      o.textContent = m;
      metSel.appendChild(o);
    });
    if (tr.metric) metSel.value = tr.metric;

    const opSel = document.createElement("select");
    opSel.className = "ce-tr-op";
    [">", ">=", "<", "<="].forEach((op) => {
      const o = document.createElement("option");
      o.value = op;
      o.textContent = op;
      opSel.appendChild(o);
    });
    if (tr.op) opSel.value = tr.op;

    const thrIn = document.createElement("input");
    thrIn.type = "number";
    thrIn.step = "0.05";
    thrIn.className = "ce-tr-thresh";
    thrIn.title = "Threshold";
    thrIn.value = String(tr.threshold ?? 0.65);

    const holdIn = document.createElement("input");
    holdIn.type = "number";
    holdIn.step = "0.1";
    holdIn.min = "0";
    holdIn.className = "ce-tr-hold";
    holdIn.title = "Hold (s)";
    holdIn.value = String(tr.holdSec ?? 0.5);

    const tgtSel = document.createElement("select");
    tgtSel.className = "ce-tr-targetCue";
    (state.snapshot?.cues || []).forEach((c, i) => {
      const o = document.createElement("option");
      o.value = c.id;
      o.textContent = `${i + 1}. ${c.name || c.id}`;
      tgtSel.appendChild(o);
    });
    if (tr.targetCue) tgtSel.value = tr.targetCue;

    const delBtn = document.createElement("button");
    delBtn.type = "button";
    delBtn.className = "btn btn-xs btn-danger-soft";
    delBtn.textContent = "✕";
    delBtn.addEventListener("click", () => row.remove());

    row.appendChild(chSel);
    row.appendChild(metSel);
    row.appendChild(opSel);
    row.appendChild(thrIn);
    row.appendChild(holdIn);
    row.appendChild(tgtSel);
    row.appendChild(delBtn);
    wrap.appendChild(row);
  }

  function openCueEditModal(idx, cue) {
    $("ce-idx").value = String(idx);
    $("ce-name").value = cue.name || cue.id || "";
    $("ce-fadeTime").value = String(cue.fadeTime ?? 0);
    $("ce-autoFollowSec").value = cue.autoFollowSec !== null && cue.autoFollowSec !== undefined ? String(cue.autoFollowSec) : "";

    const afSel = $("ce-autoFollowTarget");
    afSel.innerHTML = `<option value="">${t("ceAutoNextOpt")}</option>`;
    (state.snapshot?.cues || []).forEach((c, i) => {
      const o = document.createElement("option");
      o.value = c.id;
      o.textContent = `${i + 1}. ${c.name || c.id}`;
      afSel.appendChild(o);
    });
    afSel.value = cue.autoFollowTarget || "";

    const osWrap = $("ce-oneshots-list");
    osWrap.innerHTML = "";
    const oneShots = Array.isArray(cue.oneShots) ? cue.oneShots : [];
    if (!oneShots.length) {
      osWrap.innerHTML = `<div class="panel-hint ce-empty-hint">${t("ceNoOneShots")}</div>`;
    } else {
      oneShots.forEach((os) => addOneShotRow(os));
    }

    const trWrap = $("ce-triggers-list");
    trWrap.innerHTML = "";
    const triggers = Array.isArray(cue.audioTriggers) ? cue.audioTriggers : [];
    if (!triggers.length) {
      trWrap.innerHTML = `<div class="panel-hint ce-empty-hint">${t("ceNoTriggers")}</div>`;
    } else {
      triggers.forEach((tr) => addTriggerRow(tr));
    }

    populateCueMidiFields(cue.midiTrigger || null);
    const mlBtn = $("btn-ce-midi-learn");
    if (mlBtn) {
      const isLearning = Number(state.snapshot?.midiLearningCue ?? -1) === idx;
      mlBtn.classList.toggle("is-learning", isLearning);
      mlBtn.textContent = isLearning ? t("btnMidiLearning") : t("btnMidiLearn");
    }

    $("cue-edit-modal").classList.remove("hidden");
  }

  function renderMidiSources() {
    const srcs = state.midiSources;
    const ctrlPort = state.machineInfo?.config?.network?.oscControlPort || 57120;
    const activeFilt = String(state.snapshot?.midiDeviceFilter ?? state.machineInfo?.config?.midi?.inputDevice ?? "");
    const statusEl = $("ext-ctrl-status");
    if (statusEl) {
      const devShort = activeFilt ? (activeFilt.length > 22 ? activeFilt.slice(0, 21) + "…" : activeFilt) : t("midiAllShort");
      statusEl.textContent = `OSC :${ctrlPort} · MIDI: ${devShort}`;
    }

    // Populate MIDI device filter dropdown (always keeps selected saved device even before scan!)
    const sel = $("midi-device-select");
    if (sel) {
      sel.innerHTML = `<option value="">${t("optMidiAllDevices")}</option>`;
      const list = Array.isArray(srcs) ? [...srcs] : [];
      if (activeFilt && !list.includes(activeFilt)) list.unshift(activeFilt);
      list.forEach((name) => {
        const opt = document.createElement("option");
        opt.value = name;
        opt.textContent = name;
        sel.appendChild(opt);
      });
      sel.value = activeFilt;
    }

    const text = srcs === undefined
      ? t("midiDevicesHint")
      : srcs.length === 0
      ? t("midiNoDevices")
      : srcs.join(" · ");
    if ($("setup-midi-devices")) $("setup-midi-devices").textContent = text;
  }

  function formatMidiShort(mt) {
    if (!mt || typeof mt !== "object") return "—";
    const base = mt.type === "cc" ? `CC ${mt.cc}` : mt.type === "program" ? `PC ${mt.program}` : `Note ${mt.note}`;
    return mt.chan !== null && mt.chan !== undefined ? `${base} c${Number(mt.chan) + 1}` : base;
  }

  function renderMidiTransportGrid() {
    const grid = $("midi-transport-grid");
    if (!grid) return;
    const map = state.snapshot?.midiTransport || {};
    const learningAct = String(state.snapshot?.midiLearningTransport || "");
    const actions = [
      ["go", "▶ GO"],
      ["goback", "◀ GO-BACK"],
      ["stepNext", "Step +"],
      ["stepPrev", "Step -"],
      ["stop", "■ Stop"],
      ["muteOsc", "🔇 Mute"],
    ];
    grid.innerHTML = "";
    actions.forEach(([act, label]) => {
      const mt = map[act];
      const isLearn = learningAct === act;
      const mode = mt?.mode === "toggle" ? "toggle" : "latch";
      const item = document.createElement("div");
      item.className = `mt-item ${mt ? "has-map" : ""} ${isLearn ? "is-learning" : ""}`;

      const lbl = document.createElement("span");
      lbl.className = "mt-lbl";
      lbl.textContent = label;

      const val = document.createElement("span");
      val.className = "mt-val";
      val.textContent = isLearn ? "…" : formatMidiShort(mt);

      const btns = document.createElement("div");
      btns.className = "mt-btns";

      if (mt) {
        const mBtn = document.createElement("button");
        mBtn.type = "button";
        mBtn.className = `mt-mode-btn ${mode === "toggle" ? "is-toggle" : ""}`;
        mBtn.textContent = mode === "toggle" ? "Toggle" : "Latch";
        mBtn.title = t("tipMidiMode");
        mBtn.addEventListener("click", () => {
          sendCmd("/ui/cmd/midi/set_transport_mode", [act, mode === "toggle" ? "latch" : "toggle"]);
        });
        btns.appendChild(mBtn);
      }

      const lBtn = document.createElement("button");
      lBtn.type = "button";
      lBtn.className = `btn btn-xs ${isLearn ? "is-learning" : ""}`;
      lBtn.textContent = isLearn ? "■" : "🎹";
      lBtn.title = t("tipMidiTransportLearn");
      lBtn.addEventListener("click", () => {
        sendCmd("/ui/cmd/midi/learn_transport", [isLearn ? "" : act]);
      });
      btns.appendChild(lBtn);

      if (mt) {
        const cBtn = document.createElement("button");
        cBtn.type = "button";
        cBtn.className = "btn btn-xs";
        cBtn.textContent = "✕";
        cBtn.title = t("btnMidiClear");
        cBtn.addEventListener("click", () => {
          sendCmd("/ui/cmd/midi/set_transport", [act, ""]);
        });
        btns.appendChild(cBtn);
      }

      item.appendChild(lbl);
      item.appendChild(val);
      item.appendChild(btns);
      grid.appendChild(item);
    });
  }

  async function copyTextToClipboard(text, okMsg) {
    try {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        await navigator.clipboard.writeText(text);
      } else {
        const ta = document.createElement("textarea");
        ta.value = text;
        document.body.appendChild(ta);
        ta.select();
        document.execCommand("copy");
        ta.remove();
      }
      showToast("ok", okMsg || t("oscSheetCopied"));
    } catch (_) {
      showToast("warn", t("oscSheetCopyFail"));
    }
  }

  function renderOscIoModal() {
    const snap = state.snapshot || {};
    const targets = snap.targets || [];
    const routes = snap.routes || [];
    const ctrlPort = state.machineInfo?.config?.network?.oscControlPort || 57120;

    if ($("osc-io-in-h3")) {
      $("osc-io-in-h3").textContent = t("oscIoInH3Fmt", { port: ctrlPort });
    }

    // 1A. Destinations table
    const tgWrap = $("osc-io-targets");
    if (tgWrap) {
      if (!targets.length) {
        tgWrap.innerHTML = `<div class="panel-hint">${t("oscIoNoTargets")}</div>`;
      } else {
        tgWrap.innerHTML = `
          <table class="osc-io-table">
            <thead><tr>
              <th>${t("oscIoColStatus")}</th>
              <th>${t("oscIoColDest")}</th>
              <th>Preset</th>
              <th>IP : Port</th>
              <th>Cap (Hz)</th>
            </tr></thead>
            <tbody>
              ${targets.map((tg) => `
                <tr>
                  <td class="${tg.enabled ? "osc-io-badge-on" : "osc-io-badge-off"}">${tg.enabled ? "ON" : "OFF"}</td>
                  <td><strong>${tg.id}</strong></td>
                  <td>${presetDisplayLabel(tg.appPreset)}</td>
                  <td><code>${tg.host}:${tg.port}</code></td>
                  <td>${tg.maxRateHz} Hz</td>
                </tr>
              `).join("")}
            </tbody>
          </table>`;
      }
    }

    // 1B. Outgoing routes table
    const rtWrap = $("osc-io-routes");
    if (rtWrap) {
      if (!routes.length) {
        rtWrap.innerHTML = `<div class="panel-hint">${t("noRoutesHint")}</div>`;
      } else {
        rtWrap.innerHTML = `
          <table class="osc-io-table">
            <thead><tr>
              <th>Gate</th>
              <th>${t("stripWord")}</th>
              <th>${t("oscIoColSource")}</th>
              <th>Mode</th>
              <th>${t("oscIoColDest")}</th>
              <th>${t("oscIoColAddr")}</th>
              <th>${t("oscIoColRange")}</th>
              <th></th>
            </tr></thead>
            <tbody>
              ${routes.map((r) => {
                const rangeStr = r.raw ? t("rawUnit") : `${r.outMin ?? 0}..${r.outMax ?? 1}`;
                return `
                  <tr>
                    <td class="${r.gate ? "osc-io-badge-on" : "osc-io-badge-off"}">${r.gate ? "ON" : "OFF"}</td>
                    <td>Ch ${r.ch}</td>
                    <td>${sourceLabel(r.source)}</td>
                    <td>${r.mode}</td>
                    <td>${r.target}</td>
                    <td><code>${r.address}</code></td>
                    <td><code>${rangeStr}</code></td>
                    <td><button type="button" class="btn btn-xs osc-io-cp" data-copy="${r.address}">📋</button></td>
                  </tr>`;
              }).join("")}
            </tbody>
          </table>`;
        rtWrap.querySelectorAll(".osc-io-cp").forEach((b) => {
          b.addEventListener("click", () => copyTextToClipboard(b.dataset.copy, `${b.dataset.copy} ✓`));
        });
      }
    }

    // 2. Incoming OSC IN reference table
    const inWrap = $("osc-io-in-table");
    if (inWrap) {
      const inCmds = [
        ["/cue/go", "<idOrIdx> [fadeSec]", "/cue/go 0  |  /cue/go \"cue_2_active\" 1.5", t("oscInCueGoDesc")],
        ["/cue/next", "[fadeSec]", "/cue/next  |  /cue/next 0.5", t("oscInCueNextDesc")],
        ["/cue/prev", "[fadeSec]", "/cue/prev  |  /cue/prev 1.0", t("oscInCuePrevDesc")],
        ["/cue/stop", "(none)", "/cue/stop", t("oscInCueStopDesc")],
        ["/gate", "<routeId> <0|1>", "/gate \"ch1_loud_video\" 1", t("oscInGateDesc")],
        ["/osc/mute", "<0|1>", "/osc/mute 1  |  /osc/mute 0", t("oscInMuteDesc")],
        ["/dsp/channel", "<ch 1..16> <0|1>", "/dsp/channel 1 1", t("oscInDspChDesc")],
        ["/dsp/block", "<ch> <block> <0|1>", "/dsp/block 1 \"pitch\" 0", t("oscInDspBlkDesc")],
      ];
      inWrap.innerHTML = `
        <table class="osc-io-table">
          <thead><tr>
            <th>${t("oscIoColAddr")}</th>
            <th>Args</th>
            <th>${t("oscIoColExample")}</th>
            <th>${t("oscIoColEffect")}</th>
            <th></th>
          </tr></thead>
          <tbody>
            ${inCmds.map(([addr, argFmt, ex, desc]) => `
              <tr>
                <td><code>${addr}</code></td>
                <td><code>${argFmt}</code></td>
                <td><code>${ex}</code></td>
                <td>${desc}</td>
                <td><button type="button" class="btn btn-xs osc-io-cp" data-copy="${addr}">📋</button></td>
              </tr>`).join("")}
          </tbody>
        </table>`;
      inWrap.querySelectorAll(".osc-io-cp").forEach((b) => {
        b.addEventListener("click", () => copyTextToClipboard(b.dataset.copy, `${b.dataset.copy} ✓`));
      });
    }
  }

  function populateCueMidiFields(mt) {
    if (!$("ce-midi-type")) return;
    if (!mt || typeof mt !== "object") {
      $("ce-midi-type").value = "";
      $("ce-midi-num").value = "";
      $("ce-midi-chan").value = "";
      if ($("ce-midi-mode")) $("ce-midi-mode").value = "latch";
      return;
    }
    const tp = mt.type || "noteOn";
    $("ce-midi-type").value = tp;
    const num = tp === "cc" ? mt.cc : tp === "program" ? mt.program : mt.note;
    $("ce-midi-num").value = num !== null && num !== undefined ? String(num) : "";
    $("ce-midi-chan").value = mt.chan !== null && mt.chan !== undefined ? String(Number(mt.chan) + 1) : "";
    if ($("ce-midi-mode")) $("ce-midi-mode").value = mt.mode === "toggle" ? "toggle" : "latch";
  }

  function buildOscRoutingSheet() {
    const snap = state.snapshot;
    if (!snap) return "";
    const targets = snap.targets || [];
    const routes = snap.routes || [];
    const lines = [];
    const pName = snap.projectName || "analysis-and-descriptors";
    lines.push(`# OSC Routing Sheet — ${pName}`);
    lines.push("");
    lines.push("## OSC Destinations");
    if (!targets.length) {
      lines.push("- (none)");
    } else {
      targets.forEach((tg) => {
        lines.push(`- **${tg.id}** [${tg.enabled ? "ON" : "OFF"}] → \`${tg.host}:${tg.port}\` (preset: ${tg.appPreset || "custom"}, cap: ${tg.maxRateHz} Hz)`);
      });
    }
    lines.push("");
    lines.push("## OSC Messages / Routes");
    if (!routes.length) {
      lines.push("- (none)");
    } else {
      lines.push("| Gate | Strip | Descriptor | Mode | Destination | OSC Address | Range |");
      lines.push("| :--- | :---: | :--- | :--- | :--- | :--- | :--- |");
      routes.forEach((r) => {
        const tg = targets.find((x) => x.id === r.target);
        const destStr = tg ? `${r.target} (${tg.host}:${tg.port})` : r.target;
        const rangeStr = r.raw ? "raw (dB/MIDI/int)" : `${r.outMin ?? 0}..${r.outMax ?? 1}`;
        lines.push(`| ${r.gate ? "ON" : "OFF"} | Ch ${r.ch} | ${r.source} | ${r.mode} | ${destStr} | \`${r.address}\` | ${rangeStr} |`);
      });
    }
    lines.push("");
    lines.push("## External Show Control (Incoming OSC on port 57120)");
    lines.push("- `/cue/go <idOrIdx> [fadeSec]` · `/cue/next [fadeSec]` · `/cue/prev [fadeSec]` · `/cue/stop` · `/gate <routeId> <0|1>`");
    return lines.join("\n");
  }

  // =========================================================================
  // 60 fps Animation Loop (Dynamic Scope Renders ONLY Active Analyses!)
  // =========================================================================

  const scopeCanvas = $("scope-canvas");
  const ctx = scopeCanvas.getContext("2d");
  const mfccCanvas = $("mfcc-canvas");
  const mctx = mfccCanvas ? mfccCanvas.getContext("2d") : null;
  const scopeColors = {
    bg: "#070a0f", grid: "rgba(128, 145, 175, 0.2)", muted: "#8b9bb4",
    accent: "#38bdf8", green: "#34d399", amber: "#fbbf24", violet: "#a78bfa", rose: "#fb7185",
  };

  function refreshScopeColors() {
    const cs = getComputedStyle(document.documentElement);
    const g = (v, fb) => cs.getPropertyValue(v).trim() || fb;
    scopeColors.bg = g("--bg", "#070a0f");
    scopeColors.muted = g("--muted", "#8b9bb4");
    scopeColors.accent = g("--accent", "#38bdf8");
    scopeColors.green = g("--green", "#34d399");
    scopeColors.amber = g("--amber", "#fbbf24");
    scopeColors.violet = g("--violet", "#a78bfa");
    scopeColors.rose = g("--rose", "#fb7185");
  }

  function clearScope() {
    state.scope.loud.fill(0);
    state.scope.env.fill(0);
    state.scope.pitch.fill(0);
    state.scope.cent.fill(0);
    state.scope.speed.fill(0);
    state.scope.metaTrend.fill(0);
    state.scope.onset.fill(0);
    state.scope.pendingOnset = false;
    state.scope.head = 0;
  }

  function drawScope() {
    const fCh = getFocusedStrip();
    const an = fCh?.analyses || { loudness: true, onset: true, pitch: true, spectral: true, mfccMel: false, meta: true };
    const w = scopeCanvas.width;
    const h = scopeCanvas.height;

    ctx.fillStyle = scopeColors.bg;
    ctx.fillRect(0, 0, w, h);

    ctx.strokeStyle = scopeColors.grid;
    ctx.lineWidth = 1;
    for (let g = 1; g < 4; g++) {
      const y = (h * g) / 4;
      ctx.beginPath();
      ctx.moveTo(0, y);
      ctx.lineTo(w, y);
      ctx.stroke();
    }

    // Subtle dB scale labels on the left axis whenever Loudness is enabled
    if (an.loudness) {
      ctx.fillStyle = scopeColors.muted;
      ctx.font = "9px ui-monospace, Menlo, monospace";
      ctx.fillText("0 dB", 4, 12);
      ctx.fillText("-24", 4, h * 0.34);
      ctx.fillText("-48", 4, h * 0.67);
      ctx.fillText("-72", 4, h - 5);
    }

    const sc = state.scope;
    const dx = w / (SCOPE_LEN - 1);

    // Onset vertical markers (ONLY if Enveloppe & Attaques is enabled!)
    if (an.onset) {
      ctx.strokeStyle = scopeColors.rose;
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
    }

    const drawTrace = (buf, color, lw = 1.6, dashed = false) => {
      ctx.strokeStyle = color;
      ctx.lineWidth = lw;
      ctx.setLineDash(dashed ? [4, 3] : []);
      ctx.beginPath();
      for (let i = 0; i < SCOPE_LEN; i++) {
        const idx = (sc.head + i) % SCOPE_LEN;
        const x = i * dx;
        const y = h - (clamp01(buf[idx]) * (h - 14) + 7);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.stroke();
      ctx.setLineDash([]);
    };

    if (an.onset) drawTrace(sc.env, scopeColors.green, 1.4);
    if (an.meta) {
      drawTrace(sc.metaTrend, "rgba(244, 114, 182, 0.7)", 1.3, true);
      drawTrace(sc.speed, "#f472b6", 1.6);
    }
    if (an.pitch) drawTrace(sc.pitch, scopeColors.violet, 1.7);
    if (an.spectral) drawTrace(sc.cent, scopeColors.amber, 1.5);
    if (an.loudness) drawTrace(sc.loud, scopeColors.accent, 2.0);

    // Live perceptive HUD overlay inside the graph (normalized to ONLY enabled analyses)
    const hud = $("scope-hud");
    if (hud) {
      const ft = state.focusTelem;
      const parts = [];
      if (an.loudness) {
        const dbTxt = ft.loudDb <= -119 ? "-∞ dB" : `${ft.loudDb.toFixed(1)} dB`;
        parts.push(`<span style="color:var(--accent)">Vol ${dbTxt}</span>`);
      }
      if (an.pitch) {
        const hz = ft.pitchMidi > 0 ? Math.round(440 * Math.pow(2, (ft.pitchMidi - 69) / 12)) : 0;
        const pTxt = ft.pitchMidi > 0 ? `${midiToNote(ft.pitchMidi)} · ${ft.pitchMidi.toFixed(1)} (${hz} Hz)` : "—";
        parts.push(`<span style="color:var(--violet)">Pitch ${pTxt}</span>`);
      }
      if (an.spectral && ft.centMidi > 0) {
        parts.push(`<span style="color:var(--amber)">Cent ${ft.centMidi.toFixed(0)} MIDI</span>`);
      }
      if (an.meta) {
        const arrow = ft.loudSlope > 0.54 ? "↗" : ft.loudSlope < 0.46 ? "↘" : "→";
        const ePct = Math.round(clamp01(state.metaLive.musicalEnergy) * 100);
        parts.push(`<span style="color:#f472b6">Meta E:${ePct}% · ${ft.onsetDensity.toFixed(1)}/s · ${ft.tempoBpm.toFixed(0)} BPM ${arrow}</span>`);
      }
      hud.innerHTML = parts.join("");
      hud.classList.toggle("hidden", !parts.length);
    }

    if (an.mfccMel && mctx) drawMfccBars();
  }

  function drawMfccBars() {
    const w = mfccCanvas.width;
    const h = mfccCanvas.height;
    mctx.fillStyle = scopeColors.bg;
    mctx.fillRect(0, 0, w, h);

    const midX = w * 0.52;
    // Left half: 16 MelBands (0..1)
    const melW = (midX - 24) / 16;
    mctx.fillStyle = scopeColors.muted;
    mctx.font = "9px ui-monospace, Menlo, monospace";
    mctx.fillText("16 MelBands", 6, 11);
    for (let i = 0; i < 16; i++) {
      const v = clamp01(state.melVec[i]);
      const bh = Math.max(2, v * (h - 18));
      mctx.fillStyle = scopeColors.green;
      mctx.fillRect(8 + i * melW, h - bh - 3, Math.max(2, melW - 3), bh);
    }

    // Divider
    mctx.strokeStyle = scopeColors.grid;
    mctx.beginPath();
    mctx.moveTo(midX, 4);
    mctx.lineTo(midX, h - 4);
    mctx.stroke();

    // Right half: 13 MFCC coefficients (bipolar around midline)
    const mfccW = (w - midX - 18) / 13;
    const zeroY = (h + 10) * 0.5;
    mctx.fillStyle = scopeColors.muted;
    mctx.fillText("13 MFCC", midX + 8, 11);
    mctx.strokeStyle = scopeColors.grid;
    mctx.beginPath();
    mctx.moveTo(midX + 6, zeroY);
    mctx.lineTo(w - 6, zeroY);
    mctx.stroke();
    for (let i = 0; i < 13; i++) {
      const norm = Math.max(-1, Math.min(1, state.mfccVec[i] / 40.0));
      const bh = norm * (h * 0.36);
      mctx.fillStyle = norm >= 0 ? scopeColors.amber : scopeColors.violet;
      if (bh >= 0) mctx.fillRect(midX + 8 + i * mfccW, zeroY - bh, Math.max(2, mfccW - 3), Math.max(1.5, bh));
      else mctx.fillRect(midX + 8 + i * mfccW, zeroY, Math.max(2, mfccW - 3), Math.max(1.5, -bh));
    }
  }

  function animationLoop(nowMs) {
    $("cpu-readout").textContent = `${state.cpuAvg.toFixed(1)}%`;

    const ov = state.overview[state.focusCh - 1];
    if (ov) {
      const pct = clamp01((ov.rmsDb + 72) / 72) * 100;
      $("focus-meter-fill").style.width = `${pct.toFixed(1)}%`;
      $("focus-rms-db").textContent = ov.rmsDb <= -119 ? "-∞ dB" : `${ov.rmsDb.toFixed(1)} dB`;
      $("focus-onset-led").classList.toggle("flash", nowMs < ov.onsetFlashUntil);
    }

    const ft = state.focusTelem;
    $("ro-loud").textContent = ft.loudDb <= -119 ? "-∞ dB" : `${ft.loudDb.toFixed(1)} dB`;
    $("ro-env").textContent = `env ${ft.grainerEnv.toFixed(2)}`;
    $("ro-pitch").textContent = ft.pitchMidi > 0 ? `${midiToNote(ft.pitchMidi)} (${ft.pitchMidi.toFixed(1)})` : "—";
    $("ro-cent").textContent = ft.centMidi > 0 ? `${ft.centMidi.toFixed(0)} MIDI · ${ft.flatDb.toFixed(0)} dB` : "—";
    $("ro-speed").textContent = `${ft.onsetDensity.toFixed(1)}/s · ${ft.tempoBpm.toFixed(0)} BPM`;

    // Live high-level musical meta-descriptors strip inside Card 6
    const ml = state.metaLive;
    const ePct = Math.round(clamp01(ml.musicalEnergy) * 100);
    if ($("meta-energy-fill")) $("meta-energy-fill").style.width = `${ePct}%`;
    if ($("meta-energy-val")) $("meta-energy-val").textContent = `${ePct}%`;
    const pChip = $("meta-phrase-chip");
    if (pChip && $("meta-phrase-val")) {
      const playing = ml.phraseActive > 0;
      pChip.classList.toggle("is-playing", playing);
      $("meta-phrase-val").textContent = playing
        ? `▶ ${t("mcPhrasePlay")} ${ml.phraseDurationSec.toFixed(1)}s`
        : `⏸ ${t("mcPhraseRest")} ${ml.silenceDurationSec.toFixed(1)}s`;
    }
    if ($("meta-groove-val")) $("meta-groove-val").textContent = `${Math.round(clamp01(ml.rhythmicRegularity) * 100)}%`;
    if ($("meta-contour-val")) {
      const arrow = ml.melodicContour > 0.56 ? "↗" : ml.melodicContour < 0.44 ? "↘" : "—";
      $("meta-contour-val").textContent = `${arrow} ${ml.pitchRangeSemi.toFixed(0)}st`;
    }
    if ($("meta-tonal-val")) $("meta-tonal-val").textContent = `${Math.round(clamp01(ml.tonality) * 100)}%`;
    if ($("meta-flux-val")) $("meta-flux-val").textContent = `${Math.round(clamp01(ml.timbreFlux) * 100)}%`;
    if ($("meta-ens-val")) $("meta-ens-val").textContent = `${ml.ensembleVoices}/${ml.ensembleActive}`;

    // Live Card 7: ML Timbre Classifier readout & probability bars
    const fChNow = getFocusedStrip();
    if (fChNow?.analyses?.ml) {
      const mll = state.mlLive;
      const winPill = $("ml-winner-pill");
      const confEl = $("ml-conf-readout");
      const roMl = $("ro-ml");
      if (mll.trained && mll.classIdx >= 0) {
        const cPct = Math.round(clamp01(mll.conf) * 100);
        if (winPill) {
          winPill.textContent = `#${mll.classIdx + 1} ${mll.className}`;
          winPill.classList.add("is-trained");
        }
        if (confEl) confEl.textContent = `${cPct}%`;
        if (roMl) roMl.textContent = `${mll.className} (${cPct}%)`;
      } else {
        if (winPill) {
          winPill.textContent = state.mlState?.trained ? t("mlWaitingSound") : t("mlUntrained");
          winPill.classList.remove("is-trained");
        }
        if (confEl) confEl.textContent = "—";
        if (roMl) roMl.textContent = state.mlState?.trained ? t("mlReady") : t("mlUntrained");
      }
      const nCls = state.mlState?.classes?.length || 0;
      for (let i = 0; i < nCls; i++) {
        const pPct = Math.round(clamp01(mll.probs[i] || 0) * 100);
        const f1 = $(`ml-inline-fill-${i}`);
        const t1 = $(`ml-inline-pct-${i}`);
        const f2 = $(`ml-row-fill-${i}`);
        const t2 = $(`ml-row-pct-${i}`);
        const rEl = $(`ml-row-${i}`);
        if (f1) f1.style.width = `${pPct}%`;
        if (t1) t1.textContent = `${pPct}%`;
        if (f2) f2.style.width = `${pPct}%`;
        if (t2) t2.textContent = `${pPct}%`;
        if (rEl) rEl.classList.toggle("is-winner", mll.trained && mll.classIdx === i);
      }
    }

    if (state.graphsVisible) drawScope();

    // Update live per-strip rack meters (active analysis meter OR live hardware input preview for OFF strips)
    const snapChannels = state.snapshot?.channels || [];
    if (snapChannels.length) {
      for (let i = 0; i < snapChannels.length; i++) {
        const c = snapChannels[i];
        const ch = c.ch;
        const fill = $(`sc-fill-${ch}`);
        if (!fill) continue;
        const dbEl = $(`sc-db-${ch}`);
        const sigLed = $(`sc-sig-${ch}`);
        const onsetLed = $(`sc-onset-${ch}`);
        const card = $(`strip-card-${ch}`);
        const o = state.overview[ch - 1];
        const hwIdx = Math.max(0, Number(c.hwBus || ch) - 1);
        const hwDb = hwIdx < state.hwLevelsCount ? state.hwLevelsDb[hwIdx] : -120;
        const db = c.active ? (o ? o.rmsDb : -120) : hwDb;
        const hasSig = db > -55;
        const pct = clamp01((db + 72) / 72) * 100;

        fill.style.width = `${pct.toFixed(1)}%`;
        if (dbEl) {
          dbEl.textContent = db <= -115 ? "-∞" : `${Math.round(db)} dB`;
          dbEl.classList.toggle("has-sig", hasSig);
        }
        if (sigLed) {
          sigLed.classList.toggle("is-sim", !!c.testSource);
          sigLed.classList.toggle("is-live", !c.testSource && !!c.active && hasSig);
          sigLed.classList.toggle("is-preview", !c.testSource && !c.active && hasSig);
        }
        if (card) {
          card.classList.toggle("has-hw-sig", !c.active && hasSig);
        }
        if (onsetLed && o) {
          onsetLed.classList.toggle("flash", !!c.active && nowMs < o.onsetFlashUntil);
        }
      }
    }

    // Update hardware signal summary pill (only rebuild DOM when active input set changes!)
    const hwPill = $("hw-signal-pill");
    if (hwPill) {
      const liveIns = [];
      const maxScan = Math.min(state.hwLevelsCount, state.snapshot?.maxPhysicalInputs || state.hwLevelsCount);
      for (let i = 0; i < maxScan; i++) {
        if (state.hwLevelsDb[i] > -55) liveIns.push(i + 1);
      }
      const sigKey = `${state.lang}:${liveIns.join(",")}`;
      if (sigKey !== state.lastHwPillSigKey) {
        state.lastHwPillSigKey = sigKey;
        hwPill.classList.toggle("has-signal", liveIns.length > 0);
        hwPill.innerHTML = "";
        if (!liveIns.length) {
          hwPill.textContent = t("hwSignalNone");
        } else {
          const lbl = document.createElement("span");
          lbl.textContent = `● ${t("hwSignalPrefix")} :`;
          hwPill.appendChild(lbl);
          liveIns.slice(0, 10).forEach((inCh) => {
            const chip = document.createElement("button");
            chip.type = "button";
            chip.className = "hw-sig-chip";
            chip.textContent = `In ${inCh}`;
            chip.addEventListener("click", () => {
              const chs = state.snapshot?.channels || [];
              const existing = chs.find((x) => x.active && Number(x.hwBus || x.ch) === inCh);
              if (existing) {
                state.focusCh = existing.ch;
                clearScope();
                sendCmd("/ui/cmd/focus", [existing.ch]);
                renderSnapshotUI();
              } else {
                sendCmd("/ui/cmd/channel/hwbus", [state.focusCh, inCh]);
                showToast("ok", t("toastHwQuickPatch", { ch: state.focusCh, inCh }));
              }
            });
            hwPill.appendChild(chip);
          });
          if (liveIns.length > 10) {
            const more = document.createElement("span");
            more.textContent = `+${liveIns.length - 10}`;
            hwPill.appendChild(more);
          }
        }
      }
    }

    if (state.workspaceMode === "show") {
      for (let ch = 1; ch <= NUM_STRIPS; ch++) {
        const fill = $(`sm-fill-${ch}`);
        const led = $(`sm-led-${ch}`);
        if (!fill) continue;
        const o = state.overview[ch - 1];
        fill.style.width = `${(clamp01((o.rmsDb + 72) / 72) * 100).toFixed(1)}%`;
        if (led) led.classList.toggle("flash", nowMs < o.onsetFlashUntil);
      }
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
  function goCue(idx) { sendCmd("/ui/cmd/cue/go", [idx, getFadeArg()]); }

  function wireControls() {
    // Sync graph slot (Edit = between Steps 2 & 3 | Show = top of Cuelist) and ON/OFF visibility
    const syncGraphPlacementAndVisibility = () => {
      const graphEl = $("graph-section");
      const slotEdit = $("graph-slot-edit");
      const slotShow = $("graph-slot-show");
      if (graphEl && slotEdit && slotShow) {
        if (state.workspaceMode === "show") {
          if (graphEl.parentElement !== slotShow) slotShow.appendChild(graphEl);
        } else {
          if (graphEl.parentElement !== slotEdit) slotEdit.insertBefore(graphEl, slotEdit.firstChild);
        }
      }
      if (graphEl) graphEl.classList.toggle("hidden", !state.graphsVisible);
      if (slotEdit) slotEdit.classList.toggle("hidden", !state.graphsVisible || state.workspaceMode === "show");
      if (slotShow) slotShow.classList.toggle("graph-collapsed", !state.graphsVisible);
      if ($("btn-toggle-graphs")) {
        $("btn-toggle-graphs").classList.toggle("is-on", state.graphsVisible);
        $("btn-toggle-graphs").innerHTML = state.graphsVisible ? t("graphsOn") : t("graphsOff");
      }
    };

    // Instant floating bilingual help tooltip for every control with [data-tooltip]
    const tipEl = $("ad-tooltip");
    let tipTimer = null;
    let tipTarget = null;
    const hideTip = () => {
      if (tipTimer) { clearTimeout(tipTimer); tipTimer = null; }
      tipTarget = null;
      if (tipEl) tipEl.classList.add("hidden");
    };
    const placeTip = (x, y) => {
      if (!tipEl || tipEl.classList.contains("hidden")) return;
      const pad = 12;
      const rect = tipEl.getBoundingClientRect();
      let left = x + 14;
      let top = y + 16;
      if (left + rect.width + pad > window.innerWidth) left = Math.max(pad, x - rect.width - 14);
      if (top + rect.height + pad > window.innerHeight) top = Math.max(pad, y - rect.height - 14);
      tipEl.style.left = `${left}px`;
      tipEl.style.top = `${top}px`;
    };
    document.addEventListener("mouseover", (e) => {
      const host = e.target.closest("[data-tooltip]");
      if (!host) { hideTip(); return; }
      if (host === tipTarget) return;
      hideTip();
      tipTarget = host;
      const txt = host.dataset.tooltip;
      if (!txt || !tipEl) return;
      const mx = e.clientX, my = e.clientY;
      tipTimer = setTimeout(() => {
        tipEl.textContent = txt;
        tipEl.classList.remove("hidden");
        placeTip(mx, my);
      }, 140);
    });
    document.addEventListener("mousemove", (e) => {
      if (tipTarget && tipEl && !tipEl.classList.contains("hidden")) placeTip(e.clientX, e.clientY);
    });
    document.addEventListener("mouseout", (e) => {
      if (tipTarget && (!e.relatedTarget || !tipTarget.contains(e.relatedTarget))) hideTip();
    });
    document.addEventListener("pointerdown", hideTip);
    window.addEventListener("scroll", hideTip, true);

    // Workspace Mode switcher (Edit vs Show, persisted in localStorage)
    const applyWorkspaceMode = (mode) => {
      state.workspaceMode = mode === "show" ? "show" : "edit";
      localStorage.setItem("ad_mode", state.workspaceMode);
      document.body.classList.toggle("mode-show", state.workspaceMode === "show");
      if ($("btn-mode-edit")) $("btn-mode-edit").classList.toggle("active", state.workspaceMode === "edit");
      if ($("btn-mode-show")) $("btn-mode-show").classList.toggle("active", state.workspaceMode === "show");
      syncGraphPlacementAndVisibility();
    };
    applyWorkspaceMode(state.workspaceMode);
    if ($("btn-mode-edit")) $("btn-mode-edit").addEventListener("click", () => applyWorkspaceMode("edit"));
    if ($("btn-mode-show")) $("btn-mode-show").addEventListener("click", () => applyWorkspaceMode("show"));

    // Language switcher (FR | EN, persisted in localStorage)
    ["fr", "en"].forEach((code) => {
      $(`btn-lang-${code}`).addEventListener("click", () => {
        state.lang = code;
        localStorage.setItem("ad_lang", code);
        applyLanguage();
        updateOscMonButtonLabel();
        if (state.oscMonOpen) renderOscMonitor();
      });
    });

    // DAW Theme switcher (pure CSS, persisted in localStorage)
    const applyTheme = (th) => {
      state.theme = th || "default";
      localStorage.setItem("ad_theme", state.theme);
      if (state.theme === "default") delete document.documentElement.dataset.theme;
      else document.documentElement.dataset.theme = state.theme;
      if ($("theme-select")) $("theme-select").value = state.theme;
      refreshScopeColors();
    };
    applyTheme(state.theme);
    if ($("theme-select")) {
      $("theme-select").addEventListener("change", (e) => applyTheme(e.target.value));
    }

    // Generic collapsible settings drawers on Preproc & Analysis cards
    document.querySelectorAll(".drawer-toggle").forEach((btn) => {
      btn.addEventListener("click", () => {
        const target = $(btn.dataset.drawer);
        if (!target) return;
        const isNowOpen = target.classList.toggle("hidden") === false;
        btn.classList.toggle("is-on", isNowOpen);
        if (isNowOpen) sendCmd("/ui/cmd/cond/get", [state.focusCh]);
      });
    });

    // Block diagram toggle (completely hidden when OFF, persisted)
    $("diagram-section").classList.toggle("hidden", !state.diagramVisible);
    $("btn-toggle-diagram").classList.toggle("is-on", state.diagramVisible);
    $("btn-toggle-diagram").addEventListener("click", () => {
      state.diagramVisible = !state.diagramVisible;
      localStorage.setItem("ad_diagram", state.diagramVisible ? "on" : "off");
      $("diagram-section").classList.toggle("hidden", !state.diagramVisible);
      $("btn-toggle-diagram").classList.toggle("is-on", state.diagramVisible);
      $("btn-toggle-diagram").innerHTML = state.diagramVisible ? t("diagramOn") : t("diagramOff");
    });

    // Global collapsible stages (1, 2, 3, 4, 5) — unified across all 16 strips & persisted in localStorage
    const setStageCollapsed = (stageId, collapsed) => {
      const card = $(stageId);
      if (!card) return;
      state.collapsedStages[stageId] = !!collapsed;
      try { localStorage.setItem("ad_collapsed_stages", JSON.stringify(state.collapsedStages)); } catch (_) {}
      card.classList.toggle("is-collapsed", !!collapsed);
      const btn = card.querySelector(`.stage-collapse-btn[data-collapse-stage="${stageId}"]`);
      if (btn) {
        btn.textContent = collapsed ? "▸" : "▾";
        btn.setAttribute("aria-expanded", collapsed ? "false" : "true");
      }
    };
    document.querySelectorAll(".stage-collapse-btn[data-collapse-stage]").forEach((btn) => {
      const sid = btn.dataset.collapseStage;
      setStageCollapsed(sid, !!state.collapsedStages[sid]);
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        setStageCollapsed(sid, !state.collapsedStages[sid]);
      });
    });

    // Clickable SVG diagram blocks -> expand if collapsed, scroll to & highlight target section
    document.querySelectorAll("#block-diagram-svg .diag-node").forEach((node) => {
      node.addEventListener("click", () => {
        const targetId = node.dataset.jump;
        if (state.collapsedStages[targetId]) setStageCollapsed(targetId, false);
        const targetEl = targetId === "cuelist-col" ? document.querySelector(".cuelist-col") : $(targetId);
        if (targetEl) {
          targetEl.scrollIntoView({ behavior: "smooth", block: "nearest" });
          targetEl.classList.add("stage-flash");
          setTimeout(() => targetEl.classList.remove("stage-flash"), 700);
        }
      });
    });

    // Concepts & Original Sources modal
    $("btn-concepts").addEventListener("click", () => $("concepts-modal").classList.remove("hidden"));
    $("btn-concepts-close").addEventListener("click", () => $("concepts-modal").classList.add("hidden"));

    // Graphs toggle (ON by default, completely hidden when OFF, persisted)
    $("btn-toggle-graphs").addEventListener("click", () => {
      state.graphsVisible = !state.graphsVisible;
      localStorage.setItem("ad_graphs", state.graphsVisible ? "on" : "off");
      syncGraphPlacementAndVisibility();
    });

    // Clean Quit button
    $("btn-quit").addEventListener("click", () => {
      if (window.confirm(t("confirmQuit"))) {
        state.shuttingDown = true;
        sendCmd("/ui/cmd/system/shutdown", []);
      }
    });

    // Cuelist file operations
    $("btn-cuelist-load").addEventListener("click", () => {
      sendCmd("/ui/cmd/cuelist/list", []);
      $("load-modal").classList.remove("hidden");
    });
    $("btn-load-close").addEventListener("click", () => $("load-modal").classList.add("hidden"));
    $("btn-load-refresh").addEventListener("click", () => sendCmd("/ui/cmd/cuelist/list", []));

    $("btn-cuelist-save").addEventListener("click", () => {
      if (state.snapshot?.filePath) {
        sendCmd("/ui/cmd/cuelist/save", [state.snapshot.filePath]);
      } else {
        const name = window.prompt(t("promptSaveAs"), t("defaultSaveFile"));
        if (name) sendCmd("/ui/cmd/cuelist/save", [name]);
      }
    });
    $("btn-cuelist-saveas").addEventListener("click", () => {
      const defName = state.snapshot?.filePath ? state.snapshot.filePath.split("/").pop() : t("defaultSaveFile");
      const name = window.prompt(t("promptSaveAsShort"), defName);
      if (name) sendCmd("/ui/cmd/cuelist/save", [name]);
    });
    $("btn-cuelist-clear").addEventListener("click", () => {
      if (window.confirm(t("confirmClear"))) {
        sendCmd("/ui/cmd/cuelist/clear", []);
      }
    });
    if ($("btn-cuelist-compare")) {
      $("btn-cuelist-compare").addEventListener("click", () => openCompareModal());
    }
    if ($("btn-compare-close")) {
      $("btn-compare-close").addEventListener("click", () => $("compare-modal").classList.add("hidden"));
    }
    if ($("btn-compare-popout")) {
      $("btn-compare-popout").addEventListener("click", () => {
        const srcParam = state.compare.srcFile ? `&src=${encodeURIComponent(state.compare.srcFile)}` : "";
        window.open(`/?view=compare${srcParam}`, "ad_cuelist_compare", "width=1220,height=820");
        $("compare-modal").classList.add("hidden");
      });
    }
    if ($("btn-cmp-refresh")) {
      $("btn-cmp-refresh").addEventListener("click", () => {
        sendCmd("/ui/cmd/cuelist/list", []);
        if (state.compare.srcFile) loadCompareSourceFile(state.compare.srcFile);
      });
    }
    if ($("cmp-src-select")) {
      $("cmp-src-select").addEventListener("change", (e) => {
        const fn = e.target.value;
        if (fn) loadCompareSourceFile(fn);
      });
    }
    if ($("btn-cmp-save-dst")) {
      $("btn-cmp-save-dst").addEventListener("click", () => $("btn-cuelist-save").click());
    }
    const execCompareImport = (mode) => {
      const cmp = state.compare;
      if (!cmp.srcFile || cmp.srcIdx === null) return;
      const mergeDeps = $("cmp-merge-deps") ? ($("cmp-merge-deps").checked ? 1 : 0) : 1;
      let destIdx = -1;
      if (mode === "after") {
        destIdx = cmp.dstIdx !== null ? cmp.dstIdx + 1 : -1;
        sendCmd("/ui/cmd/cue/import_from_file", [cmp.srcFile, cmp.srcIdx, destIdx, "insert", mergeDeps]);
        cmp.dstIdx = destIdx >= 0 ? destIdx : (state.snapshot?.cues?.length || 0);
      } else if (mode === "replace") {
        if (cmp.dstIdx === null) return;
        const dstCue = (state.snapshot?.cues || [])[cmp.dstIdx];
        const srcCue = (cmp.srcData?.cues || [])[cmp.srcIdx];
        if (!dstCue || !srcCue) return;
        if (!window.confirm(t("cmpConfirmReplace", { dst: dstCue.name || dstCue.id, src: srcCue.name || srcCue.id }))) {
          return;
        }
        sendCmd("/ui/cmd/cue/import_from_file", [cmp.srcFile, cmp.srcIdx, cmp.dstIdx, "replace", mergeDeps]);
      } else {
        sendCmd("/ui/cmd/cue/import_from_file", [cmp.srcFile, cmp.srcIdx, -1, "insert", mergeDeps]);
        cmp.dstIdx = state.snapshot?.cues?.length || 0;
      }
    };
    if ($("btn-cmp-import-end")) $("btn-cmp-import-end").addEventListener("click", () => execCompareImport("end"));
    if ($("btn-cmp-import-after")) $("btn-cmp-import-after").addEventListener("click", () => execCompareImport("after"));
    if ($("btn-cmp-replace")) $("btn-cmp-replace").addEventListener("click", () => execCompareImport("replace"));

    // D::Light-style Sequential Transport:
    //   GO      -> fade into queued Next Cue (yellow) using its fadeTime (or override)
    //   GO-BACK -> reverse fade back to previous Cue using active Cue's fadeTime (or override)
    //   Step +  -> instant jump to next Cue (0s fade)
    //   Step -  -> instant jump to previous Cue (0s fade)
    const runGo = () => {
      const cues = state.snapshot?.cues || [];
      if (!cues.length) return;
      if (state.nextCueIdx !== null && state.nextCueIdx >= 0 && state.nextCueIdx < cues.length) {
        goCue(state.nextCueIdx);
      } else {
        sendCmd("/ui/cmd/cue/next", [getFadeArg()]);
      }
    };
    const runGoBack = () => {
      const cues = state.snapshot?.cues || [];
      const activeIdx = state.snapshot?.currentCueIndex;
      if (!cues.length || activeIdx === null || activeIdx === undefined || activeIdx <= 0) return;
      const override = getFadeArg();
      const reverseFade = override >= 0 ? override : Number(cues[activeIdx]?.fadeTime ?? 0);
      sendCmd("/ui/cmd/cue/go", [activeIdx - 1, reverseFade]);
    };
    $("btn-go").addEventListener("click", runGo);
    $("btn-goback").addEventListener("click", runGoBack);
    $("btn-step-next").addEventListener("click", () => sendCmd("/ui/cmd/cue/next", [0.0]));
    $("btn-step-prev").addEventListener("click", () => sendCmd("/ui/cmd/cue/prev", [0.0]));
    $("btn-stop").addEventListener("click", () => sendCmd("/ui/cmd/cue/stop", []));

    $("btn-cue-new").addEventListener("click", () => {
      const n = (state.snapshot?.cues?.length || 0) + 1;
      const name = window.prompt(t("promptCueName"), t("defaultCueName", { n }));
      if (!name) return;
      const fadeStr = window.prompt(t("promptCueFade"), "1.0");
      const fade = Number.isFinite(Number(fadeStr)) ? Number(fadeStr) : 1.0;
      const id = `cue_${n}_${Date.now().toString(36).slice(-4)}`;
      sendCmd("/ui/cmd/cue/add", [JSON.stringify({ id, name, fadeTime: fade })]);
    });
    $("btn-cue-capture").addEventListener("click", () => {
      if (state.snapshot?.currentCueIndex === null || state.snapshot?.currentCueIndex === undefined) {
        showToast("warn", t("toastNoActiveCue"));
        return;
      }
      sendCmd("/ui/cmd/cue/capture_full", [state.snapshot.currentCueIndex]);
    });

    // Unified Strip Rack view toggle (Active vs All 16) + 1:1 quick patch
    const setStripsView = (mode) => {
      state.stripsViewMode = mode === "active" ? "active" : "all";
      localStorage.setItem("ad_strips_view", state.stripsViewMode);
      renderStripTabs(state.snapshot?.channels || []);
    };
    if ($("btn-strips-active")) {
      $("btn-strips-active").addEventListener("click", () => setStripsView("active"));
    }
    if ($("btn-strips-all")) {
      $("btn-strips-all").addEventListener("click", () => setStripsView("all"));
    }
    if ($("btn-strips-patch-1to16")) {
      $("btn-strips-patch-1to16").addEventListener("click", () => {
        sendCmd("/ui/cmd/channels/patch_1to16", []);
      });
    }

    // Step 1: Input controls
    $("focus-hwbus").addEventListener("change", (e) => {
      sendCmd("/ui/cmd/channel/hwbus", [state.focusCh, Number(e.target.value)]);
    });
    $("focus-ch-name").addEventListener("change", (e) => {
      sendCmd("/ui/cmd/channel/name", [state.focusCh, e.target.value]);
    });
    if ($("focus-preset-select")) {
      $("focus-preset-select").addEventListener("change", (e) => {
        const pid = e.target.value;
        if (!pid) return;
        sendCmd("/ui/cmd/channel/preset", [state.focusCh, pid]);
        e.target.value = "";
      });
    }
    $("btn-focus-dsp").addEventListener("click", () => {
      const fCh = getFocusedStrip();
      sendCmd("/ui/cmd/dsp/channel", [state.focusCh, fCh?.active ? 0 : 1]);
    });
    const triggerTestSource = (enable) => {
      const sel = $("test-mode-select").value || "0";
      if (!enable) {
        sendCmd("/ui/cmd/test/source", [state.focusCh, 0, 0, 440.0, 2.5]);
      } else if (sel.startsWith("file:")) {
        sendCmd("/ui/cmd/test/file", [state.focusCh, 1, sel.slice(5)]);
      } else {
        sendCmd("/ui/cmd/test/source", [state.focusCh, 1, Number(sel || 0), 440.0, 2.5]);
      }
    };
    $("btn-test-source").addEventListener("click", () => {
      const fCh = getFocusedStrip();
      triggerTestSource(!fCh?.testSource);
    });
    $("test-mode-select").addEventListener("change", () => {
      const fCh = getFocusedStrip();
      const sel = $("test-mode-select").value || "0";
      // Auto-start playback immediately when selecting an audio file from audio_samples/
      if (fCh?.testSource || sel.startsWith("file:")) triggerTestSource(true);
    });
    if ($("btn-refresh-samples")) {
      $("btn-refresh-samples").addEventListener("click", () => sendCmd("/ui/cmd/test/files", []));
    }

    // Step 2 & 3: All Preproc, Envelope & FluCoMa DSP parameters (saved/recalled Cue-by-Cue)
    Object.keys(DSP_PARAM_DEFAULTS).forEach((p) => {
      const el = $(`param-${p}`);
      if (!el) return;
      const evtName = el.type === "checkbox" || el.tagName === "SELECT" ? "change" : "input";
      el.addEventListener(evtName, () => {
        const val = el.type === "checkbox" ? (el.checked ? 1 : 0) : Number(el.value);
        const vEl = $(`val-${p}`);
        if (vEl) vEl.textContent = formatDspParam(p, val);
        if (p === "onsetMode") updateOnsetModeVisibility();
        sendCmd("/ui/cmd/dsp/param", [state.focusCh, p, val]);
      });
    });

    // Quick Conditioning sliders directly inside Step 3 cards
    [
      ["loudnessDb", "smoothAttackMs", "qcond-loudnessDb-smoothAttackMs", "val-cond-loud-att"],
      ["loudnessDb", "smoothReleaseMs", "qcond-loudnessDb-smoothReleaseMs", "val-cond-loud-rel"],
      ["pitchMidi", "smoothAttackMs", "qcond-pitchMidi-smoothAttackMs", "val-cond-pitch-att"],
      ["pitchMidi", "smoothReleaseMs", "qcond-pitchMidi-smoothReleaseMs", "val-cond-pitch-rel"],
      ["centroid", "smoothAttackMs", "qcond-centroid-smoothAttackMs", "val-cond-cent-att"],
      ["centroid", "smoothReleaseMs", "qcond-centroid-smoothReleaseMs", "val-cond-cent-rel"],
    ].forEach(([dk, pk, elId, vId]) => {
      const el = $(elId);
      if (!el) return;
      el.addEventListener("input", () => {
        const v = Number(el.value);
        if ($(vId)) $(vId).textContent = String(v);
        sendCmd("/ui/cmd/cond/set", [state.focusCh, dk, JSON.stringify({ [pk]: v })]);
      });
    });
    if ($("qcond-pitchConf")) {
      $("qcond-pitchConf").addEventListener("input", (e) => {
        const v = Number(e.target.value);
        if ($("val-qcond-pitchConf")) $("val-qcond-pitchConf").textContent = v.toFixed(2);
        sendCmd("/ui/cmd/cond/set", [state.focusCh, "_channel", JSON.stringify({ pitchConfThresh: v })]);
      });
    }

    // Step 3F: Meta-Descriptor settings sliders
    [
      ["phraseThreshDb", 0],
      ["phraseHoldSec", 1],
      ["densityWindowSec", 1],
      ["maxDensityHz", 0],
      ["slewMs", 0],
      ["history", 0],
      ["ctrlWindowSize", 0],
    ].forEach(([mk, dec]) => {
      const el = $(`meta-${mk}`);
      if (!el) return;
      el.addEventListener("input", () => {
        const v = Number(el.value);
        const ve = $(`val-meta-${mk}`);
        if (ve) ve.textContent = v.toFixed(dec);
        sendCmd("/ui/cmd/meta/set", [state.focusCh, JSON.stringify({ [mk]: v })]);
      });
    });

    // Step 3: Selectable Analyses checkboxes (1..6 + optional 7. ML Classifier)
    ["loudness", "onset", "pitch", "spectral", "mfccMel", "meta", "ml"].forEach((k) => {
      const cb = $(`an-${k}`);
      if (!cb) return;
      cb.addEventListener("change", () => {
        sendCmd("/ui/cmd/channel/analysis", [state.focusCh, k, cb.checked ? 1 : 0]);
        if (k === "ml" && cb.checked) sendCmd("/ui/cmd/ml/get", [state.focusCh]);
      });
    });

    // Step 3G: Small-Data ML Timbre Classifier controls
    if ($("btn-ml-add")) {
      $("btn-ml-add").addEventListener("click", () => sendCmd("/ui/cmd/ml/add_class", [state.focusCh, ""]));
    }
    if ($("btn-ml-train")) {
      $("btn-ml-train").addEventListener("click", () => sendCmd("/ui/cmd/ml/train", [state.focusCh]));
    }
    if ($("btn-ml-reset")) {
      $("btn-ml-reset").addEventListener("click", () => sendCmd("/ui/cmd/ml/reset", [state.focusCh]));
    }
    [
      ["minLoudDb", 0, 1],
      ["smoothFrames", 0, 1],
      ["kNeighbors", 0, 1],
      ["minConf", 0, 100],
    ].forEach(([mk, dec, scale]) => {
      const el = $(`ml-${mk}`);
      if (!el) return;
      el.addEventListener("input", () => {
        const v = Number(el.value);
        const ve = $(`val-ml-${mk}`);
        if (ve) ve.textContent = v.toFixed(dec);
        sendCmd("/ui/cmd/ml/config", [state.focusCh, JSON.stringify({ [mk]: v / scale })]);
      });
    });

    // Global Mute OSC kill-switch & Stop All Tests safety button
    if ($("btn-osc-mute")) {
      $("btn-osc-mute").addEventListener("click", () => {
        const muted = !!state.snapshot?.oscMuted;
        sendCmd("/ui/cmd/osc/mute", [muted ? 0 : 1]);
      });
    }
    if ($("btn-stop-all-tests")) {
      $("btn-stop-all-tests").addEventListener("click", () => {
        sendCmd("/ui/cmd/test/stop_all", []);
      });
    }
    ["btn-midi-scan-cl", "btn-midi-scan-setup"].forEach((id) => {
      if ($(id)) $(id).addEventListener("click", () => sendCmd("/ui/cmd/midi/scan", []));
    });
    if ($("midi-device-select")) {
      $("midi-device-select").addEventListener("change", (e) => {
        sendCmd("/ui/cmd/midi/set_device", [e.target.value || ""]);
      });
    }
    if ($("btn-midi-clear-all")) {
      $("btn-midi-clear-all").addEventListener("click", () => {
        sendCmd("/ui/cmd/midi/clear_all_transport", []);
      });
    }
    // Collapsible External Control bar above Cuelist (Edit-only, collapsed by default)
    const setExtCtrlOpen = (open) => {
      const box = $("ext-ctrl-box");
      const btn = $("btn-toggle-ext-ctrl");
      if (!box || !btn) return;
      box.classList.toggle("is-collapsed", !open);
      btn.textContent = open ? "▾" : "▸";
      btn.setAttribute("aria-expanded", open ? "true" : "false");
      try { localStorage.setItem("ad_ext_ctrl_open", open ? "on" : "off"); } catch (_) {}
      if (open && state.midiSources === undefined) sendCmd("/ui/cmd/midi/scan", []);
    };
    setExtCtrlOpen(localStorage.getItem("ad_ext_ctrl_open") === "on");
    if ($("btn-toggle-ext-ctrl")) {
      $("btn-toggle-ext-ctrl").addEventListener("click", () => {
        const isClosed = $("ext-ctrl-box")?.classList.contains("is-collapsed");
        setExtCtrlOpen(!!isClosed);
      });
    }
    if ($("btn-midi-learn-active")) {
      $("btn-midi-learn-active").addEventListener("click", () => {
        const learningIdx = Number(state.snapshot?.midiLearningCue ?? -1);
        if (learningIdx >= 0) {
          sendCmd("/ui/cmd/midi/learn", [-1]);
          return;
        }
        const cues = state.snapshot?.cues || [];
        if (!cues.length) return;
        const targetIdx = state.snapshot?.currentCueIndex ?? 0;
        sendCmd("/ui/cmd/midi/learn", [targetIdx]);
      });
    }
    if ($("ext-ctrl-pill")) {
      $("ext-ctrl-pill").addEventListener("click", () => {
        if (state.workspaceMode === "edit") {
          setExtCtrlOpen(true);
          $("ext-ctrl-box")?.scrollIntoView({ behavior: "smooth", block: "nearest" });
        } else {
          renderOscIoModal();
          $("osc-io-modal").classList.remove("hidden");
        }
      });
    }
    if ($("btn-copy-osc-sheet")) {
      $("btn-copy-osc-sheet").addEventListener("click", () => {
        const text = buildOscRoutingSheet();
        if (text) copyTextToClipboard(text, t("oscSheetCopied"));
      });
    }
    const openOscIoPage = () => {
      renderOscIoModal();
      $("osc-io-modal").classList.remove("hidden");
    };
    ["btn-open-osc-io", "btn-open-osc-io-cl"].forEach((id) => {
      if ($(id)) $(id).addEventListener("click", openOscIoPage);
    });
    if ($("btn-osc-io-close")) {
      $("btn-osc-io-close").addEventListener("click", () => $("osc-io-modal").classList.add("hidden"));
    }
    if ($("btn-osc-io-copy")) {
      $("btn-osc-io-copy").addEventListener("click", () => {
        const text = buildOscRoutingSheet();
        if (text) copyTextToClipboard(text, t("oscSheetCopied"));
      });
    }
    if ($("btn-osc-io-ping")) {
      $("btn-osc-io-ping").addEventListener("click", () => sendCmd("/ui/cmd/osc/ping", []));
    }

    // Step 4: Learn & Per-Descriptor Conditioning Drawer
    $("btn-learn").addEventListener("click", () => {
      const fCh = getFocusedStrip();
      if (fCh?.learning) sendCmd("/ui/cmd/learn/stop", [state.focusCh, 1]);
      else sendCmd("/ui/cmd/learn/start", [state.focusCh]);
    });
    $("btn-learn-reset").addEventListener("click", () => sendCmd("/ui/cmd/learn/reset", [state.focusCh]));

    $("btn-toggle-cond").addEventListener("click", () => {
      state.condDrawerOpen = !state.condDrawerOpen;
      $("cond-drawer").classList.toggle("hidden", !state.condDrawerOpen);
      $("btn-toggle-cond").classList.toggle("is-on", state.condDrawerOpen);
      if (state.condDrawerOpen) sendCmd("/ui/cmd/cond/get", [state.focusCh]);
    });
    $("cond-desc").addEventListener("change", renderCondDrawer);
    const sendCondPatch = (patch) => {
      sendCmd("/ui/cmd/cond/set", [state.focusCh, $("cond-desc").value || "loudnessDb", JSON.stringify(patch)]);
    };
    if ($("cond-inMin")) $("cond-inMin").addEventListener("change", (e) => sendCondPatch({ inMin: Number(e.target.value) }));
    if ($("cond-inMax")) $("cond-inMax").addEventListener("change", (e) => sendCondPatch({ inMax: Number(e.target.value) }));
    $("cond-curve").addEventListener("change", (e) => sendCondPatch({ curve: e.target.value }));
    $("cond-median").addEventListener("change", (e) => sendCondPatch({ medianSize: Number(e.target.value) }));
    $("cond-invert").addEventListener("change", (e) => sendCondPatch({ invert: e.target.checked }));
    $("cond-attack").addEventListener("input", (e) => {
      $("val-cond-attack").textContent = e.target.value;
      sendCondPatch({ smoothAttackMs: Number(e.target.value) });
    });
    $("cond-release").addEventListener("input", (e) => {
      $("val-cond-release").textContent = e.target.value;
      sendCondPatch({ smoothReleaseMs: Number(e.target.value) });
    });
    $("cond-pitchConf").addEventListener("input", (e) => {
      const v = Number(e.target.value);
      $("val-cond-pitchConf").textContent = v.toFixed(2);
      sendCmd("/ui/cmd/cond/set", [state.focusCh, "_channel", JSON.stringify({ pitchConfThresh: v })]);
    });

    // Step 5: Collapsible Live OSC Monitor Drawer (Page auto-clear / Live Table — ZERO autoscroll)
    if ($("osc-mon-mode")) {
      $("osc-mon-mode").value = state.oscMonMode;
      $("osc-mon-mode").addEventListener("change", (e) => {
        state.oscMonMode = e.target.value === "table" ? "table" : "page";
        localStorage.setItem("ad_osc_mon_mode", state.oscMonMode);
        renderOscMonitor();
      });
    }
    const setOscMonOpen = (open) => {
      state.oscMonOpen = !!open;
      $("osc-mon-drawer").classList.toggle("hidden", !state.oscMonOpen);
      $("btn-toggle-osc-mon").classList.toggle("is-on", state.oscMonOpen);
      updateOscMonButtonLabel();
      if (state.oscMonOpen) renderOscMonitor();
    };
    $("btn-toggle-osc-mon").addEventListener("click", () => setOscMonOpen(!state.oscMonOpen));
    if ($("btn-osc-mon-hide")) {
      $("btn-osc-mon-hide").addEventListener("click", () => setOscMonOpen(false));
    }
    $("btn-osc-ping").addEventListener("click", () => {
      sendCmd("/ui/cmd/osc/ping", []);
    });
    $("btn-osc-mon-pause").addEventListener("click", () => {
      state.oscMonPaused = !state.oscMonPaused;
      $("btn-osc-mon-pause").textContent = state.oscMonPaused ? t("btnResume") : t("btnPause");
      $("btn-osc-mon-pause").classList.toggle("is-on", state.oscMonPaused);
    });
    $("btn-osc-mon-clear").addEventListener("click", () => {
      state.oscPageLines = [];
      state.oscTable = {};
      state.oscTotalLogged = 0;
      updateOscMonButtonLabel();
      renderOscMonitor();
    });

    // Visual Cue Editor Modal
    $("btn-ce-close").addEventListener("click", () => {
      if (Number(state.snapshot?.midiLearningCue ?? -1) >= 0) sendCmd("/ui/cmd/midi/learn", [-1]);
      $("cue-edit-modal").classList.add("hidden");
    });
    if ($("btn-ce-midi-learn")) {
      $("btn-ce-midi-learn").addEventListener("click", () => {
        const idx = Number($("ce-idx").value);
        const already = Number(state.snapshot?.midiLearningCue ?? -1) === idx;
        sendCmd("/ui/cmd/midi/learn", [already ? -1 : idx]);
      });
    }
    if ($("btn-ce-midi-clear")) {
      $("btn-ce-midi-clear").addEventListener("click", () => {
        if (Number(state.snapshot?.midiLearningCue ?? -1) >= 0) sendCmd("/ui/cmd/midi/learn", [-1]);
        populateCueMidiFields(null);
      });
    }
    $("btn-ce-add-oneshot").addEventListener("click", () => addOneShotRow({}));
    $("btn-ce-add-trigger").addEventListener("click", () => addTriggerRow({}));
    $("btn-ce-save").addEventListener("click", () => {
      const idx = Number($("ce-idx").value);
      if (Number(state.snapshot?.midiLearningCue ?? -1) >= 0) sendCmd("/ui/cmd/midi/learn", [-1]);
      const afRaw = $("ce-autoFollowSec").value.trim();
      const autoFollowSec = afRaw === "" ? null : Number(afRaw);
      const autoFollowTarget = $("ce-autoFollowTarget").value || null;

      const oneShots = [];
      document.querySelectorAll("#ce-oneshots-list .ce-os-row").forEach((row) => {
        const address = row.querySelector(".ce-os-addr").value.trim();
        if (!address) return;
        oneShots.push({
          target: row.querySelector(".ce-os-target").value || "default",
          address,
          args: parseCsvArgs(row.querySelector(".ce-os-args").value),
        });
      });

      const audioTriggers = [];
      document.querySelectorAll("#ce-triggers-list .ce-tr-row").forEach((row, ti) => {
        const targetCue = row.querySelector(".ce-tr-targetCue").value;
        if (!targetCue) return;
        audioTriggers.push({
          id: `atrig_${idx}_${ti}`,
          ch: Number(row.querySelector(".ce-tr-ch").value || 1),
          metric: row.querySelector(".ce-tr-metric").value || "speed",
          op: row.querySelector(".ce-tr-op").value || ">",
          threshold: Number(row.querySelector(".ce-tr-thresh").value || 0.5),
          holdSec: Number(row.querySelector(".ce-tr-hold").value || 0.3),
          targetCue,
          cooldownSec: 2.0,
          oneShot: true,
        });
      });

      let midiTrigger = null;
      const mType = $("ce-midi-type")?.value || "";
      const mNumRaw = ($("ce-midi-num")?.value || "").trim();
      if (mType && mNumRaw !== "") {
        const num = Math.max(0, Math.min(127, Math.round(Number(mNumRaw))));
        const chRaw = ($("ce-midi-chan")?.value || "").trim();
        const chan = chRaw === "" ? null : Math.max(0, Math.min(15, Math.round(Number(chRaw)) - 1));
        const mode = $("ce-midi-mode")?.value === "toggle" ? "toggle" : "latch";
        midiTrigger = { type: mType, chan, mode };
        if (mType === "cc") midiTrigger.cc = num;
        else if (mType === "program") midiTrigger.program = num;
        else midiTrigger.note = num;
      }

      sendCmd("/ui/cmd/cue/edit", [idx, JSON.stringify({
        name: $("ce-name").value.trim() || `Cue ${idx + 1}`,
        fadeTime: Math.max(0, Number($("ce-fadeTime").value || 0)),
        autoFollowSec: Number.isFinite(autoFollowSec) ? autoFollowSec : null,
        autoFollowTarget,
        oneShots,
        audioTriggers,
        midiTrigger,
      })]);
      $("cue-edit-modal").classList.add("hidden");
    });

    // Step 5: Dynamic Route & Target Modals
    $("btn-add-route").addEventListener("click", () => openRouteModal(null));
    $("btn-route-close").addEventListener("click", () => $("route-modal").classList.add("hidden"));
    $("btn-rt-autogen").addEventListener("click", () => {
      routeAddrManual = false;
      autoGenerateRouteAddress();
    });
    $("rt-address").addEventListener("input", () => {
      routeAddrManual = true;
    });
    $("rt-source").addEventListener("change", () => {
      const src = $("rt-source").value;
      if (src === "onset") {
        $("rt-mode").value = "onset";
      } else if ($("rt-mode").value === "onset") {
        $("rt-mode").value = "rt";
      }
      if (src === "mlClass") $("rt-raw").checked = true;
      if (!routeAddrManual) autoGenerateRouteAddress();
      updateRouteModalHints();
    });
    ["rt-ch", "rt-target", "rt-mode"].forEach((id) => {
      $(id).addEventListener("change", () => {
        if (!routeAddrManual) autoGenerateRouteAddress();
        updateRouteModalHints();
      });
    });
    $("rt-onsetBehavior").addEventListener("change", updateRouteModalHints);
    $("btn-rt-save").addEventListener("click", () => {
      const ch = Number($("rt-ch").value || 1);
      const source = $("rt-source").value;
      const target = $("rt-target").value;
      const mode = source === "onset" ? "onset" : $("rt-mode").value;
      const id = $("rt-id").value || `ch${ch}_${source}_${target}_${Date.now().toString(36).slice(-3)}`;
      sendCmd("/ui/cmd/route/upsert", [JSON.stringify({
        id, ch, source, mode, target,
        address: $("rt-address").value.trim() || `/ch${ch}/${oscSlugFor(source)}`,
        outMin: Number($("rt-outMin").value || 0),
        outMax: Number($("rt-outMax").value || 1),
        raw: $("rt-raw").checked,
        gate: $("rt-gate").checked,
        onsetBehavior: $("rt-onsetBehavior").value || "bang",
        pulseMs: Number($("rt-pulseMs").value || 50),
      })]);
      $("route-modal").classList.add("hidden");
    });
    $("btn-rt-delete").addEventListener("click", () => {
      const rid = $("rt-id").value;
      if (rid) sendCmd("/ui/cmd/route/delete", [rid]);
      $("route-modal").classList.add("hidden");
    });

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
      if (!id) { showToast("warn", t("toastEnterTargetId")); return; }
      sendCmd("/ui/cmd/target/upsert", [JSON.stringify({
        id,
        appPreset: $("tg-preset").value,
        host: $("tg-host").value.trim() || "127.0.0.1",
        port: Number($("tg-port").value || 9000),
        maxRateHz: Number($("tg-rate").value || 60),
        defaultDeadband: Number($("tg-deadband").value || 0.002),
        enabled: true,
      })]);
      $("target-modal").classList.add("hidden");
    });
    $("btn-tg-delete").addEventListener("click", () => {
      const tid = $("tg-id").value.trim();
      if (tid && window.confirm(t("confirmDeleteTarget", { id: tid }))) {
        sendCmd("/ui/cmd/target/delete", [tid]);
        $("target-modal").classList.add("hidden");
      }
    });

    // Machine Audio & Network Setup Modal
    $("btn-setup").addEventListener("click", () => {
      $("setup-modal").classList.remove("hidden");
      sendCmd("/ui/cmd/machine/scan", []);
    });
    $("btn-setup-close").addEventListener("click", () => $("setup-modal").classList.add("hidden"));
    $("btn-setup-rescan").addEventListener("click", () => sendCmd("/ui/cmd/machine/scan", []));

    const refreshNetVisuals = () => {
      if (state.machineInfo) {
        renderNetworkInterfacesTable(
          state.machineInfo.networkInterfaces || [],
          $("cfg-aoipInterface").value,
          $("cfg-oscInterface").value
        );
      }
      checkAoipCollision();
    };
    $("cfg-aoipInterface").addEventListener("change", refreshNetVisuals);
    $("cfg-oscInterface").addEventListener("change", refreshNetVisuals);

    const getDataIface = () =>
      (state.machineInfo?.networkInterfaces || []).find((n) => n.id === $("cfg-oscInterface")?.value);
    const fillHosts = (host, bc = null) => {
      document.querySelectorAll("#cfg-targets-overrides .ov-host").forEach((i) => (i.value = host));
      if (bc !== null) $("cfg-broadcastEnabled").checked = bc;
      checkAoipCollision();
    };
    $("btn-fill-localhost").addEventListener("click", () => fillHosts("127.0.0.1", false));
    $("btn-fill-iface-ip").addEventListener("click", () => { const ni = getDataIface(); if (ni) fillHosts(ni.ip, false); });
    $("btn-fill-iface-bc").addEventListener("click", () => { const ni = getDataIface(); if (ni) fillHosts(ni.broadcast || ni.ip, true); });

    $("btn-apply-audio").addEventListener("click", () => {
      sendCmd("/ui/cmd/machine/apply_audio", [JSON.stringify({
        inDevice: $("cfg-inDevice").value,
        outDevice: "", // Auto-matched internally for pure analysis (0 output audio!)
        numInputBusChannels: Number($("cfg-numInputs").value || 16),
        sampleRate: Number($("cfg-sampleRate").value || 0),
        hardwareBufferSize: Number($("cfg-bufferSize").value || 0),
      })]);
    });

    $("btn-apply-network").addEventListener("click", () => {
      const targetOverrides = {};
      document.querySelectorAll("#cfg-targets-overrides .target-ov-row").forEach((row) => {
        targetOverrides[row.dataset.targetId] = {
          host: row.querySelector(".ov-host").value.trim() || "127.0.0.1",
          port: Number(row.querySelector(".ov-port").value || 9000),
        };
      });
      sendCmd("/ui/cmd/machine/apply_network", [JSON.stringify({
        aoipInterface: $("cfg-aoipInterface").value || "",
        oscInterface: $("cfg-oscInterface").value || "lo0",
        oscControlPort: Number($("cfg-oscControlPort").value || 57120),
        webHost: $("cfg-webHost").value || "127.0.0.1",
        broadcastEnabled: $("cfg-broadcastEnabled").checked,
        targetOverrides,
      })]);
    });

    // Help modal
    $("btn-help").addEventListener("click", () => $("help-modal").classList.remove("hidden"));
    $("btn-help-close").addEventListener("click", () => $("help-modal").classList.add("hidden"));

    ["load-modal", "setup-modal", "route-modal", "target-modal", "help-modal", "concepts-modal", "cue-edit-modal", "osc-io-modal", "compare-modal"].forEach((id) => {
      $(id).addEventListener("click", (e) => {
        if (e.target.id === id && !(id === "compare-modal" && IS_COMPARE_WINDOW)) {
          $(id).classList.add("hidden");
        }
      });
    });

    window.addEventListener("keydown", (e) => {
      if (IS_COMPARE_WINDOW) return;
      if (["INPUT", "SELECT", "TEXTAREA"].includes(document.activeElement?.tagName)) return;
      if (e.code === "Space") {
        e.preventDefault();
        if (e.shiftKey) runGoBack();
        else runGo();
      } else if (e.code === "ArrowRight") {
        e.preventDefault();
        sendCmd("/ui/cmd/cue/next", [0.0]);
      } else if (e.code === "ArrowLeft") {
        e.preventDefault();
        sendCmd("/ui/cmd/cue/prev", [0.0]);
      } else if (e.code === "Escape") {
        sendCmd("/ui/cmd/cue/stop", []);
      }
    });
  }

  // =========================================================================
  // CUELIST COMPARATOR & CUE IMPORTER (MODAL + STANDALONE POP-OUT WINDOW)
  // =========================================================================

  function isCompareVisible() {
    return IS_COMPARE_WINDOW || ($("compare-modal") && !$("compare-modal").classList.contains("hidden"));
  }

  function openCompareModal() {
    $("compare-modal").classList.remove("hidden");
    sendCmd("/ui/cmd/cuelist/list", []);
    syncCompareFileSelector();
    renderCompareDestination();
    if (state.compare.dstIdx !== null) {
      sendCmd("/ui/cmd/cue/inspect", [state.compare.dstIdx]);
    }
    renderCompareDiff();
  }

  function syncCompareFileSelector() {
    const sel = $("cmp-src-select");
    if (!sel) return;
    const files = state.cuelistFiles || [];
    const activeBase = state.snapshot?.filePath ? state.snapshot.filePath.split("/").pop() : "";
    const prev = state.compare.srcFile || URL_PARAMS.get("src") || "";

    sel.innerHTML = "";
    if (!files.length) {
      const opt = document.createElement("option");
      opt.value = "";
      opt.textContent = t("cmpSelectFilePrompt");
      sel.appendChild(opt);
      state.compare.srcFile = "";
      state.compare.srcData = null;
      state.compare.srcIdx = null;
      if (isCompareVisible()) { renderCompareSource(); renderCompareDiff(); }
      return;
    }
    files.forEach((fn) => {
      const opt = document.createElement("option");
      opt.value = fn;
      opt.textContent = fn === activeBase ? `${fn} (active)` : fn;
      sel.appendChild(opt);
    });

    let chosen = files.includes(prev) ? prev : (files.find((f) => f !== activeBase) || files[0]);
    sel.value = chosen;
    if (isCompareVisible() && chosen && (chosen !== state.compare.srcFile || !state.compare.srcData)) {
      loadCompareSourceFile(chosen);
    }
  }

  async function loadCompareSourceFile(filename) {
    state.compare.srcFile = filename;
    state.compare.srcData = null;
    state.compare.srcIdx = null;
    if ($("cmp-src-meta")) $("cmp-src-meta").textContent = "…";
    try {
      const res = await fetch(`/cues/${encodeURIComponent(filename)}`, { cache: "no-store" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const data = await res.json();
      state.compare.srcData = data;
      const cues = Array.isArray(data?.cues) ? data.cues : [];
      state.compare.srcIdx = cues.length ? 0 : null;
      renderCompareSource();
      renderCompareDiff();
    } catch (err) {
      if ($("cmp-src-meta")) $("cmp-src-meta").textContent = `Error: ${err.message}`;
      if ($("cmp-src-list")) $("cmp-src-list").innerHTML = "";
      renderCompareDiff();
    }
  }

  function normalizeSourceCueSummary(c, idx) {
    if (!c) return null;
    const dsp = c.dsp || {};
    const gates = c.gates || {};
    const openGates = Object.keys(gates).sort().filter((k) => gates[k] === true);
    const dspHighlights = {};
    const dspP = c.dspParams || {};
    Object.keys(dspP).sort().forEach((chKey) => {
      const pd = dspP[chKey] || {};
      const sub = {};
      ["analysisGainDb", "hpfFreq", "hpfBypass", "lpfFreq", "lpfBypass", "gateThreshDb", "onsetMode", "pitchAlgo"].forEach((pk) => {
        if (pd[pk] !== undefined && pd[pk] !== null) sub[pk] = pd[pk];
      });
      if (Object.keys(sub).length) dspHighlights[chKey] = sub;
    });
    return {
      index: idx,
      id: c.id || `cue_${idx + 1}`,
      name: c.name || c.id || `Cue ${idx + 1}`,
      fadeTime: Number(c.fadeTime ?? 0),
      autoFollowSec: c.autoFollowSec ?? null,
      autoFollowTarget: c.autoFollowTarget ?? null,
      midiTrigger: c.midiTrigger ?? null,
      oneShots: Array.isArray(c.oneShots) ? c.oneShots : [],
      audioTriggers: Array.isArray(c.audioTriggers) ? c.audioTriggers : [],
      activeChannels: Array.isArray(dsp.activeChannels) ? dsp.activeChannels : [],
      hwBus: dsp.hwBus || {},
      analyses: dsp.analyses || {},
      dspHighlights,
      openGates,
      totalGates: Object.keys(gates).length,
      condChannels: Object.keys(c.conditioningOverrides || {}).sort(),
      metaChannels: Object.keys(c.metaOverrides || {}).sort(),
    };
  }

  function renderCompareSource() {
    const list = $("cmp-src-list");
    const meta = $("cmp-src-meta");
    if (!list) return;
    const data = state.compare.srcData;
    const cues = Array.isArray(data?.cues) ? data.cues : [];
    const routesCount = Array.isArray(data?.routes) ? data.routes.length : 0;
    if (meta) {
      meta.textContent = data
        ? `${data.name || state.compare.srcFile} · ${cues.length} Cues · ${routesCount} routes`
        : "—";
    }
    list.innerHTML = "";
    if (!cues.length) {
      list.innerHTML = `<div class="cmp-empty">${t("cmpNoCuesSrc")}</div>`;
      updateCompareActionButtons();
      return;
    }
    cues.forEach((c, idx) => {
      const row = document.createElement("div");
      row.className = `cmp-cue-row${state.compare.srcIdx === idx ? " selected-src" : ""}`;
      const chs = Array.isArray(c?.dsp?.activeChannels) ? c.dsp.activeChannels : [];
      const openG = Object.values(c?.gates || {}).filter((v) => v === true).length;
      row.innerHTML = `
        <div class="cmp-cue-main">
          <div class="cmp-cue-title">#${idx + 1} · ${escapeHtml(c.name || c.id || `Cue ${idx + 1}`)}</div>
          <div class="cmp-cue-sub">fade ${Number(c.fadeTime ?? 0).toFixed(1)}s · ${chs.length} strips · ${openG} gates</div>
        </div>
        <div class="cmp-cue-badges">
          ${c.midiTrigger ? `<span class="badge">🎹</span>` : ""}
          ${(c.oneShots?.length || 0) > 0 ? `<span class="badge">⚡${c.oneShots.length}</span>` : ""}
        </div>
      `;
      row.addEventListener("click", () => {
        state.compare.srcIdx = idx;
        renderCompareSource();
        renderCompareDiff();
      });
      list.appendChild(row);
    });
    updateCompareActionButtons();
  }

  function renderCompareDestination() {
    const list = $("cmp-dst-list");
    const meta = $("cmp-dst-meta");
    if (!list) return;
    const snap = state.snapshot || {};
    const cues = snap.cues || [];
    const activeIdx = snap.currentCueIndex;
    if (state.compare.dstIdx !== null && state.compare.dstIdx >= cues.length) {
      state.compare.dstIdx = cues.length ? cues.length - 1 : null;
    }
    if (state.compare.dstIdx === null && cues.length) {
      state.compare.dstIdx = activeIdx !== null && activeIdx !== undefined ? activeIdx : 0;
    }
    const baseFile = snap.filePath ? snap.filePath.split("/").pop() : "unsaved";
    if (meta) {
      meta.textContent = `${snap.projectName || "Nouveau Projet"} (${baseFile}${snap.dirtyFile ? " ●" : ""}) · ${cues.length} Cues`;
    }
    const saveBtn = $("btn-cmp-save-dst");
    if (saveBtn) saveBtn.classList.toggle("is-dirty-btn", !!snap.dirtyFile);

    list.innerHTML = "";
    if (!cues.length) {
      list.innerHTML = `<div class="cmp-empty">${t("cmpNoCuesDst")}</div>`;
      updateCompareActionButtons();
      return;
    }
    cues.forEach((c, idx) => {
      const row = document.createElement("div");
      row.className = `cmp-cue-row${state.compare.dstIdx === idx ? " selected-dst" : ""}`;
      row.innerHTML = `
        <div class="cmp-cue-main">
          <div class="cmp-cue-title">#${idx + 1} · ${escapeHtml(c.name || c.id || `Cue ${idx + 1}`)}</div>
          <div class="cmp-cue-sub">fade ${Number(c.fadeTime ?? 0).toFixed(1)}s${c.autoFollowSec ? ` · auto ${c.autoFollowSec}s` : ""}</div>
        </div>
        <div class="cmp-cue-badges">
          ${activeIdx === idx ? `<span class="badge" style="color:var(--accent);border-color:var(--accent);">ACTIVE</span>` : ""}
          ${c.midiTrigger ? `<span class="badge">🎹</span>` : ""}
        </div>
      `;
      row.addEventListener("click", () => {
        state.compare.dstIdx = idx;
        renderCompareDestination();
        if (!state.compare.dstDetails[idx]) {
          sendCmd("/ui/cmd/cue/inspect", [idx]);
        }
        renderCompareDiff();
      });
      list.appendChild(row);
    });
    updateCompareActionButtons();
  }

  function updateCompareActionButtons() {
    const hasSrc = Boolean(state.compare.srcFile && state.compare.srcIdx !== null && state.compare.srcData?.cues?.[state.compare.srcIdx]);
    const hasDst = state.compare.dstIdx !== null && Boolean((state.snapshot?.cues || [])[state.compare.dstIdx]);
    if ($("btn-cmp-import-end")) $("btn-cmp-import-end").disabled = !hasSrc;
    if ($("btn-cmp-import-after")) $("btn-cmp-import-after").disabled = !hasSrc || !hasDst;
    if ($("btn-cmp-replace")) $("btn-cmp-replace").disabled = !hasSrc || !hasDst;
  }

  function formatSummaryRows(sum) {
    if (!sum) return null;
    const prefix = state.lang === "en" ? "S" : "T";
    const none = t("cmpNone");
    const nameFade = `${sum.name} · fade ${Number(sum.fadeTime ?? 0).toFixed(1)}s${sum.autoFollowSec ? ` · auto ${sum.autoFollowSec}s` : ""}`;
    const strips = (sum.activeChannels || []).length
      ? sum.activeChannels.map((ch) => {
          const hw = sum.hwBus?.[String(ch)] ?? ch;
          return `${prefix}${ch}←In ${hw}`;
        }).join(", ")
      : none;
    const analysesParts = Object.keys(sum.analyses || {}).sort((a, b) => Number(a) - Number(b)).map((ch) => {
      const a = sum.analyses[ch] || {};
      const on = Object.keys(a).filter((k) => a[k]).join(", ");
      return `${prefix}${ch}: ${on || "—"}`;
    });
    const analyses = analysesParts.length ? analysesParts.join(" | ") : none;
    const dspParts = Object.keys(sum.dspHighlights || {}).sort((a, b) => Number(a) - Number(b)).map((ch) => {
      const p = sum.dspHighlights[ch] || {};
      const bits = [];
      if (p.analysisGainDb !== undefined) bits.push(`Gain ${Number(p.analysisGainDb).toFixed(0)}dB`);
      if (p.hpfFreq !== undefined) bits.push(Number(p.hpfBypass) > 0.5 ? "HPF OFF" : `HPF ${Math.round(p.hpfFreq)}Hz`);
      if (p.lpfFreq !== undefined && Number(p.lpfBypass ?? 1) < 0.5) bits.push(`LPF ${Math.round(p.lpfFreq)}Hz`);
      if (p.gateThreshDb !== undefined) bits.push(`Gate ${Math.round(p.gateThreshDb)}dB`);
      if (p.onsetMode !== undefined) bits.push(`Onset#${p.onsetMode}`);
      if (p.pitchAlgo !== undefined) bits.push(`Pitch#${p.pitchAlgo}`);
      return `${prefix}${ch}: ${bits.join(", ")}`;
    });
    const dsp = dspParts.length ? dspParts.join(" | ") : none;
    const condBits = [];
    if ((sum.condChannels || []).length) condBits.push(`Learn: ${sum.condChannels.map((c) => `${prefix}${c}`).join(", ")}`);
    if ((sum.metaChannels || []).length) condBits.push(`Meta: ${sum.metaChannels.map((c) => `${prefix}${c}`).join(", ")}`);
    const cond = condBits.length ? condBits.join(" · ") : none;
    const gates = (sum.openGates || []).length
      ? `${sum.openGates.join(", ")} (${sum.openGates.length}/${sum.totalGates || sum.openGates.length})`
      : `0 / ${sum.totalGates || 0}`;
    const trigBits = [];
    if ((sum.oneShots || []).length) trigBits.push(`${sum.oneShots.length} one-shot(s)`);
    if ((sum.audioTriggers || []).length) trigBits.push(`${sum.audioTriggers.length} audio trigger(s)`);
    if (sum.midiTrigger) trigBits.push(`MIDI ${sum.midiTrigger.type || "note"} #${sum.midiTrigger.num ?? "?"}`);
    const triggers = trigBits.length ? trigBits.join(" · ") : none;

    return { nameFade, strips, analyses, dsp, cond, gates, triggers };
  }

  function renderCompareDiff() {
    const wrap = $("cmp-diff-content");
    if (!wrap) return;
    const srcRaw = (state.compare.srcIdx !== null && state.compare.srcData?.cues)
      ? state.compare.srcData.cues[state.compare.srcIdx]
      : null;
    const srcSum = normalizeSourceCueSummary(srcRaw, state.compare.srcIdx ?? 0);
    const dstSum = state.compare.dstIdx !== null ? (state.compare.dstDetails[state.compare.dstIdx] || null) : null;

    if (!srcSum && !dstSum) {
      wrap.innerHTML = `<div class="cmp-empty">${t("cmpPickPrompt")}</div>`;
      return;
    }

    const sFmt = formatSummaryRows(srcSum);
    const dFmt = formatSummaryRows(dstSum);
    const rows = [
      ["nameFade", t("cmpRowNameFade")],
      ["strips", t("cmpRowStrips")],
      ["analyses", t("cmpRowAnalyses")],
      ["dsp", t("cmpRowDsp")],
      ["cond", t("cmpRowCond")],
      ["gates", t("cmpRowGates")],
      ["triggers", t("cmpRowTriggers")],
    ];

    const srcHead = srcSum ? `SOURCE #${srcSum.index + 1}` : "SOURCE";
    const dstHead = dstSum ? `DESTINATION #${dstSum.index + 1}` : "DESTINATION";

    let html = `<table class="cmp-diff-table"><thead><tr><th>${t("cmpRowField")}</th><th>${escapeHtml(srcHead)}</th><th>${escapeHtml(dstHead)}</th></tr></thead><tbody>`;
    rows.forEach(([key, label]) => {
      const sv = sFmt ? sFmt[key] : "—";
      const dv = dFmt ? dFmt[key] : (state.compare.dstIdx !== null ? "…" : "—");
      const diff = Boolean(sFmt && dFmt && sv !== dv);
      html += `<tr class="${diff ? "is-diff" : ""}"><td>${escapeHtml(label)}</td><td class="cmp-mono">${escapeHtml(sv)}</td><td class="cmp-mono">${escapeHtml(dv)}</td></tr>`;
    });
    html += "</tbody></table>";
    wrap.innerHTML = html;
  }

  wireControls();
  applyLanguage();
  if (IS_COMPARE_WINDOW) {
    document.body.classList.add("view-compare-standalone");
    document.title = `⇄ ${t("cmpTitle")} — Analysis & Descriptors`;
    $("compare-modal").classList.remove("hidden");
  }
  connectWs();
  requestAnimationFrame(animationLoop);
})();
