// analysis-and-descriptors — Headless Engine Entrypoint (SuperCollider)
//
// Reads machine-local hardware & network settings from `config/machine.json`
// (strictly separate from Cuelist JSON files), boots scsynth (16/32/64 physical inputs
// for audio interfaces & Dante), loads all DSP, conditioning, meta-descriptor, OSC routing,
// Cuelist, and UI server modules.
//
// Starts with an EMPTY Cuelist by default (unless `~adConfig[\cuelistPath]` is provided);
// saved Cuelists (including `example_show.json`) can be loaded from `cues/` via UI or OSC.

(
var scDir = thisProcess.nowExecutingPath.dirname;
var projectRoot = scDir.dirname;
var cuesDir = projectRoot +/+ "cues";
var cfg = ~adConfig ?? { IdentityDictionary.new };
var server = cfg[\server] ?? { Server.default };
var machineConfigPath = cfg[\machineConfigPath] ?? { projectRoot +/+ "config/machine.json" };
var cuelistPath = cfg[\cuelistPath]; // nil by default -> start with clean empty Cuelist!
var enableUiServer = (cfg[\enableUiServer] ?? { true }).asBoolean;
var enableMidi = (cfg[\enableMidi] ?? { false }).asBoolean;
var initialCue = cfg[\initialCue] ?? { 0 };
var machineConfig, netCfg, audioCfg;
var numStrips, oscControlPort, uiRecvPort, uiPushHost, uiPushPort;
var startEngineAfterBoot, bootAndWait;

// Deterministic boot helper: resolves immediately when serverRunning == true,
// or detects early CoreAudio crash (<1s) when serverBooting drops to false.
bootAndWait = { |srv, timeoutSec = 6.0|
	var elapsed = 0.0;
	var step = 0.15;
	var ok = false;
	srv.boot;
	while { (elapsed < timeoutSec) and: { ok.not } } {
		step.wait;
		elapsed = elapsed + step;
		if (srv.serverRunning) {
			ok = true;
		} {
			if ((elapsed >= 0.75) and: { srv.serverBooting.not }) {
				elapsed = timeoutSec;
			};
		};
	};
	ok
};

// Load all engine modules
[
	"synthdefs/ad_synthdefs.scd",
	"engine/dsp_manager.scd",
	"engine/conditioning.scd",
	"engine/meta_descriptors.scd",
	"engine/ml_classifier.scd",
	"engine/json_io.scd",
	"engine/machine_config.scd",
	"engine/osc_router.scd",
	"engine/cuelist.scd",
	"engine/ui_server.scd"
].do { |relPath|
	(scDir +/+ relPath).load;
};

// Load machine-local hardware & network config (never saved in Cues)
machineConfig = ~adCreateMachineConfig.value(machineConfigPath);
audioCfg = machineConfig[\data]["audio"];
netCfg = machineConfig[\data]["network"];

// Analysis strips (16 independent strips, each freely assignable to physical inputs 1..64!)
numStrips = (cfg[\numChannels] ?? { 16 }).asInteger.clip(1, 32);
oscControlPort = cfg[\oscControlPort] ?? { (netCfg["oscControlPort"] ?? { 57120 }).asInteger };
uiRecvPort = (cfg[\uiRecvPort] ?? { netCfg["uiRecvPort"] ?? { 57121 } }).asInteger;
uiPushHost = (cfg[\uiPushHost] ?? { "127.0.0.1" }).asString;
uiPushPort = (cfg[\uiPushPort] ?? { netCfg["uiPushPort"] ?? { 57122 } }).asInteger;

startEngineAfterBoot = {
	Routine({
		var dsp, cond, meta, ml, pipe, router, cuelist, uiSrv;
		var rebootAudioFunc, isRebooting = false;

		~adLoadSynthDefs.value(server);
		server.sync;

		dsp = ~adCreateDspManager.value(server, numStrips);
		dsp.init([1]);

		cond = ~adCreateConditioner.value(numStrips);
		meta = ~adCreateMetaEngine.value(numStrips);
		ml = ~adCreateMlClassifier.value(numStrips);
		pipe = ~adAttachAnalysisPipeline.value(dsp, cond, meta, ml);

		router = ~adCreateOscRouter.value;
		cuelist = ~adCreateCuelistEngine.value(dsp, cond, meta, router, ml);
		cuelist.attachToPipeline(pipe);

		if (cuelistPath.notNil and: { File.exists(cuelistPath) }) {
			cuelist.loadFile(cuelistPath);
			machineConfig.applyNetworkOverrides(router);
			if (initialCue.notNil and: { cuelist[\cues].notEmpty }) {
				cuelist.go(initialCue);
			};
		} {
			// Clean empty startup: seed machine's configured destination targets so user can route right away
			var ov = machineConfig[\data]["network"]["targetOverrides"];
			cuelist.clearCuelist("Nouveau Projet");
			if (ov.isKindOf(Dictionary) and: { ov.notEmpty }) {
				ov.keys.asArray.sort.do { |tid|
					var cfgT = ov[tid];
					var preset = switch (tid.asString,
						"video", { "touchdesigner" },
						"audio", { "max" },
						"lights", { "lights" },
						{ "custom" }
					);
					router.setTarget(
						tid,
						cfgT["host"] ?? { "127.0.0.1" },
						cfgT["port"] ?? { 9000 },
						if (tid == "lights") { 30.0 } { if (tid == "audio") { 100.0 } { 60.0 } },
						0.002,
						true,
						preset
					);
				};
			} {
				router.setTarget("video", "127.0.0.1", 9000, 60.0, 0.002, true, "touchdesigner");
			};
			machineConfig.applyNetworkOverrides(router);
		};

		cuelist.enableOscControl(oscControlPort);
		machineConfig.applyMidiConfig(cuelist);
		if (enableMidi) { cuelist.enableMidiControl(true) };

		// Nil-safe live audio reboot routine with automatic fallback if device/SR fails
		rebootAudioFunc = { |prevAudio = nil|
			if (isRebooting) {
				if (uiSrv.notNil) { uiSrv.notify("warn", "Audio reboot already in progress...") };
			} {
				var savedCueId = cuelist[\currentCueId];
				var savedActive = (1..numStrips).select { |ch|
					var c = dsp.getChannel(ch);
					c.notNil and: { c[\active] === true }
				};
				var savedNames = (1..numStrips).collect { |ch|
					var c = dsp.getChannel(ch);
					if (c.notNil) { c[\name] } { "Tranche " ++ ch }
				};
				var savedHwBuses = (1..numStrips).collect { |ch|
					var c = dsp.getChannel(ch);
					if (c.notNil) { (c[\hwBus] ?? { ch - 1 }) + 1 } { ch }
				};
				var finishRebuild = { |statusLevel, statusMsg|
					Routine({
						~adLoadSynthDefs.value(server);
						server.sync;
						dsp.init(if (savedActive.notEmpty) { savedActive } { [1] });
						savedNames.do { |nm, idx| dsp.setChannelName(idx + 1, nm) };
						savedHwBuses.do { |hb, idx| dsp.setHwBus(idx + 1, hb) };
						pipe = ~adAttachAnalysisPipeline.value(dsp, cond, meta, ml);
						cuelist.attachToPipeline(pipe);
						if (uiSrv.notNil) { uiSrv.reattachPipe(pipe) };
						if (savedCueId.notNil) { cuelist.go(savedCueId, 0.0) };
						~ad[\pipe] = pipe;
						isRebooting = false;
						if (uiSrv.notNil) {
							uiSrv.notify(statusLevel, statusMsg);
							uiSrv.pushMachineInfo;
							uiSrv.pushSnapshot;
						};
						("[main] " ++ statusMsg).postln;
					}).play(SystemClock);
				};

				isRebooting = true;

				Routine({
					var reqDev = machineConfig[\data]["audio"]["inDevice"];
					var reqSr = machineConfig[\data]["audio"]["sampleRate"];
					var booted;
					"[main] Rebooting scsynth with updated machine audio configuration...".postln;
					if (uiSrv.notNil) { uiSrv.notify("info", "Redémarrage du serveur audio scsynth...") };

					cuelist.stopSequencer;
					dsp.cleanup;
					if (server.serverRunning) {
						server.quit;
						0.8.wait;
					};

					machineConfig.applyAudioOptions(server);
					booted = bootAndWait.value(server, 6.0);

					if (booted) {
						finishRebuild.value("ok",
							"Audio active: "
							++ (server.options.inDevice ?? { "System Default" })
							++ " @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz ("
							++ server.options.numInputBusChannels ++ " in)");
					} {
						var failMsg = "Audio boot failed ("
							++ (if (reqDev.asString.notEmpty) { reqDev } { "Default" })
							++ " @ " ++ (if (reqSr.asInteger > 0) { reqSr.asString ++ " Hz" } { "Auto" })
							++ " unsupported) — restoring safe fallback...";
						("WARNING [main]: " ++ failMsg).postln;
						if (uiSrv.notNil) { uiSrv.notify("error", failMsg) };

						if (prevAudio.isKindOf(Dictionary)) {
							machineConfig.updateAudio(prevAudio);
						} {
							machineConfig.updateAudio(Dictionary[
								"inDevice" -> "", "outDevice" -> "", "sampleRate" -> 0, "hardwareBufferSize" -> 0
							]);
						};
						machineConfig.applyAudioOptions(server);
						booted = bootAndWait.value(server, 6.0);

						if (booted) {
							finishRebuild.value("warn",
								"Audio restored: "
								++ (server.options.inDevice ?? { "System Default" })
								++ " @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz");
						} {
							var cands = machineConfig.fallbackAudioCandidates;
							var ci = 0;
							while { booted.not and: { ci < cands.size } } {
								var cand = cands[ci];
								("WARNING [main]: Trying fallback audio (" ++ cand["label"] ++ ")...").postln;
								machineConfig.updateAudio(cand);
								machineConfig.applyAudioOptions(server);
								booted = bootAndWait.value(server, 6.0);
								ci = ci + 1;
							};
							if (booted) {
								finishRebuild.value("warn",
									"Audio fell back to "
									++ (server.options.inDevice ?? { "System Default" })
									++ " @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz");
							} {
								isRebooting = false;
								if (uiSrv.notNil) {
									uiSrv.notify("error", "Unable to restart scsynth — check audio device sample rates (In/Out must match).");
									uiSrv.pushMachineInfo;
								};
							};
						};
					};
				}).play(SystemClock);
			};
		};

		if (enableUiServer) {
			var shutdownFunc = {
				"[main] Clean shutdown triggered from GUI...".postln;
				SystemClock.sched(0.15, {
					if (uiSrv.notNil) { uiSrv.cleanup };
					cuelist.cleanup;
					dsp.cleanup;
					if (server.serverRunning) { server.quit };
					SystemClock.sched(0.45, { 0.exit; nil });
					nil
				});
			};
			uiSrv = ~adCreateUiServer.value(
				server, dsp, cond, meta, pipe, router, cuelist,
				uiRecvPort, uiPushHost, uiPushPort, cuelistPath,
				machineConfig, rebootAudioFunc, shutdownFunc, cuesDir
			);
			uiSrv.start;
		};

		~ad = IdentityDictionary[
			\server -> server,
			\machineConfig -> machineConfig,
			\dsp -> dsp,
			\cond -> cond,
			\meta -> meta,
			\ml -> ml,
			\pipe -> pipe,
			\router -> router,
			\cuelist -> cuelist,
			\ui -> uiSrv,
			\rebootAudio -> rebootAudioFunc,
			\cleanup -> {
				if (uiSrv.notNil) { uiSrv.cleanup };
				cuelist.cleanup;
				dsp.cleanup;
			}
		];

		"[main] analysis-and-descriptors headless engine ready.".postln;
		("[main] Audio IN: " ++ (server.options.inDevice ?? { "System Default" })
			++ " @ " ++ (server.sampleRate ?? { 48000 }).asInteger ++ " Hz ("
			++ server.options.numInputBusChannels ++ " physical inputs)"
			++ " | Cues: " ++ cuelist[\cues].size
			++ " | OSC ctrl: " ++ oscControlPort).postln;
	}).play(SystemClock);
};

// Apply CoreAudio options before initial boot, with automatic safe fallback on failure
// (recovers cleanly from macOS Input/Output sample-rate mismatches by trying matched duplex devices)
Routine({
	var booted;
	machineConfig.applyAudioOptions(server);
	booted = bootAndWait.value(server, 8.0);
	if (booted.not) {
		var cands = machineConfig.fallbackAudioCandidates;
		var ci = 0;
		"WARNING [main]: Initial audio boot failed (check macOS Input/Output sample-rate match). Trying safe audio fallbacks...".postln;
		while { booted.not and: { ci < cands.size } } {
			var cand = cands[ci];
			("WARNING [main]: Trying fallback audio (" ++ cand["label"] ++ ")...").postln;
			machineConfig.updateAudio(cand);
			machineConfig.applyAudioOptions(server);
			booted = bootAndWait.value(server, 6.0);
			ci = ci + 1;
		};
	};
	if (booted) {
		startEngineAfterBoot.value;
	} {
		"ERROR [main]: Unable to boot scsynth with any available audio configuration. Check that macOS Input & Output devices share the same sample rate (Audio MIDI Setup).".postln;
	};
}).play(SystemClock);
)
