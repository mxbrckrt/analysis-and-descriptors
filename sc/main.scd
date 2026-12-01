// analysis-and-descriptors — Headless Engine Entrypoint (SuperCollider)
//
// Reads machine-local hardware & network settings from `config/machine.json`
// (strictly separate from Cuelist JSON files), boots scsynth (16 input channels),
// loads all DSP, conditioning, meta-descriptor, OSC routing, Cuelist, and UI server
// modules, and runs 100% headless (no browser required).
//
// Usage:
//   /Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang sc/main.scd
// Or double-click `launch.command` at the project root.

(
var scDir = thisProcess.nowExecutingPath.dirname;
var projectRoot = scDir.dirname;
var cfg = ~adConfig ?? { IdentityDictionary.new };
var server = cfg[\server] ?? { Server.default };
var machineConfigPath = cfg[\machineConfigPath] ?? { projectRoot +/+ "config/machine.json" };
var cuelistPath = cfg[\cuelistPath] ?? { projectRoot +/+ "cues/example_show.json" };
var enableUiServer = (cfg[\enableUiServer] ?? { true }).asBoolean;
var enableMidi = (cfg[\enableMidi] ?? { false }).asBoolean;
var initialCue = cfg[\initialCue] ?? { 0 };
var machineConfig, netCfg, audioCfg;
var numChannels, oscControlPort, uiRecvPort, uiPushHost, uiPushPort;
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
				// scsynth exited immediately (e.g. unsupported CoreAudio sample rate)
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

numChannels = (cfg[\numChannels] ?? { audioCfg["numInputBusChannels"] ?? { 16 } }).asInteger;
oscControlPort = cfg[\oscControlPort] ?? { (netCfg["oscControlPort"] ?? { 57120 }).asInteger };
uiRecvPort = (cfg[\uiRecvPort] ?? { netCfg["uiRecvPort"] ?? { 57121 } }).asInteger;
uiPushHost = (cfg[\uiPushHost] ?? { "127.0.0.1" }).asString;
uiPushPort = (cfg[\uiPushPort] ?? { netCfg["uiPushPort"] ?? { 57122 } }).asInteger;

startEngineAfterBoot = {
	Routine({
		var dsp, cond, meta, pipe, router, cuelist, uiSrv;
		var rebootAudioFunc, isRebooting = false;

		~adLoadSynthDefs.value(server);
		server.sync;

		dsp = ~adCreateDspManager.value(server, numChannels);
		dsp.init([1]);

		cond = ~adCreateConditioner.value(numChannels);
		meta = ~adCreateMetaEngine.value(numChannels);
		pipe = ~adAttachAnalysisPipeline.value(dsp, cond, meta);

		router = ~adCreateOscRouter.value;
		cuelist = ~adCreateCuelistEngine.value(dsp, cond, meta, router);
		cuelist.attachToPipeline(pipe);

		if (File.exists(cuelistPath)) {
			cuelist.loadFile(cuelistPath);
			machineConfig.applyNetworkOverrides(router);
			if (initialCue.notNil and: { cuelist[\cues].notEmpty }) {
				cuelist.go(initialCue);
			};
		} {
			("WARNING [main]: Cuelist file not found: " ++ cuelistPath).postln;
		};

		cuelist.enableOscControl(oscControlPort);
		if (enableMidi) { cuelist.enableMidiControl(true) };

		// Nil-safe live audio reboot routine with automatic fallback if device/SR fails
		rebootAudioFunc = { |prevAudio = nil|
			if (isRebooting) {
				if (uiSrv.notNil) { uiSrv.notify("warn", "Redémarrage audio déjà en cours...") };
			} {
				var savedCueId = cuelist[\currentCueId];
				var savedActive = (1..numChannels).select { |ch|
					var c = dsp.getChannel(ch);
					c.notNil and: { c[\active] === true }
				};
				var savedNames = (1..numChannels).collect { |ch|
					var c = dsp.getChannel(ch);
					if (c.notNil) { c[\name] } { "Ch " ++ ch }
				};
				var finishRebuild = { |statusLevel, statusMsg|
					Routine({
						~adLoadSynthDefs.value(server);
						server.sync;
						dsp.init(if (savedActive.notEmpty) { savedActive } { [1] });
						savedNames.do { |nm, idx| dsp.setChannelName(idx + 1, nm) };
						pipe = ~adAttachAnalysisPipeline.value(dsp, cond, meta);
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
							"Audio actif : "
							++ (server.options.inDevice ?? { "Défaut système" })
							++ " @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz");
					} {
						var failMsg = "Échec audio ("
							++ (if (reqDev.asString.notEmpty) { reqDev } { "Défaut" })
							++ " @ " ++ (if (reqSr.asInteger > 0) { reqSr.asString ++ " Hz" } { "Auto" })
							++ " non supporté) — restauration sécurisée...";
						("WARNING [main]: " ++ failMsg).postln;
						if (uiSrv.notNil) { uiSrv.notify("error", failMsg) };

						// Fallback 1: restore previous working audio config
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
								"Audio restauré : "
								++ (server.options.inDevice ?? { "Défaut système" })
								++ " @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz");
						} {
							// Fallback 2: pure macOS system default + Auto sample rate
							machineConfig.updateAudio(Dictionary[
								"inDevice" -> "", "outDevice" -> "", "sampleRate" -> 0, "hardwareBufferSize" -> 0
							]);
							machineConfig.applyAudioOptions(server);
							booted = bootAndWait.value(server, 6.0);
							if (booted) {
								finishRebuild.value("warn",
									"Audio basculé sur défaut système @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz");
							} {
								isRebooting = false;
								if (uiSrv.notNil) {
									uiSrv.notify("error", "Impossible de redémarrer scsynth — vérifiez les périphériques macOS.");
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
				machineConfig, rebootAudioFunc, shutdownFunc
			);
			uiSrv.start;
		};

		~ad = IdentityDictionary[
			\server -> server,
			\machineConfig -> machineConfig,
			\dsp -> dsp,
			\cond -> cond,
			\meta -> meta,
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
			++ " @ " ++ (server.sampleRate ?? { 48000 }).asInteger ++ " Hz"
			++ " | Active Cue: " ++ (cuelist[\currentCueId] ?? { "none" })
			++ " | OSC ctrl: " ++ oscControlPort).postln;
	}).play(SystemClock);
};

// Apply CoreAudio options before initial boot, with automatic safe fallback on failure
Routine({
	var booted;
	machineConfig.applyAudioOptions(server);
	booted = bootAndWait.value(server, 8.0);
	if (booted.not) {
		"WARNING [main]: Initial audio boot failed with config/machine.json; falling back to macOS System Default (Auto SR)...".postln;
		machineConfig.updateAudio(Dictionary[
			"inDevice" -> "", "outDevice" -> "", "sampleRate" -> 0, "hardwareBufferSize" -> 0
		]);
		machineConfig.applyAudioOptions(server);
		booted = bootAndWait.value(server, 8.0);
	};
	if (booted) {
		startEngineAfterBoot.value;
	} {
		"ERROR [main]: Unable to boot scsynth even with System Default audio.".postln;
	};
}).play(SystemClock);
)
