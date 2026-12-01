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

// Apply CoreAudio device, sample rate, buffer size & 16-ch options before boot
machineConfig.applyAudioOptions(server);

server.waitForBoot({
	Routine({
		var dsp, cond, meta, pipe, router, cuelist, uiSrv;
		var rebootAudioFunc;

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

		// Live audio reboot routine when user edits inDevice / outDevice / sampleRate / bufferSize
		rebootAudioFunc = {
			var savedCueId = cuelist[\currentCueId];
			var savedActive = (1..numChannels).select { |ch| dsp.getChannel(ch)[\active] };
			var savedNames = (1..numChannels).collect { |ch| dsp.getChannel(ch)[\name] };

			Routine({
				"[main] Rebooting scsynth with updated machine audio configuration...".postln;
				if (uiSrv.notNil) { uiSrv.notify("info", "Redémarrage du serveur audio scsynth...") };

				cuelist.stopSequencer;
				dsp.cleanup;
				if (server.serverRunning) {
					server.quit;
					0.6.wait;
				};

				machineConfig.applyAudioOptions(server);

				server.waitForBoot({
					Routine({
						~adLoadSynthDefs.value(server);
						server.sync;
						dsp.init(if (savedActive.notEmpty) { savedActive } { [1] });
						savedNames.do { |nm, idx| dsp.setChannelName(idx + 1, nm) };
						pipe = ~adAttachAnalysisPipeline.value(dsp, cond, meta);
						cuelist.attachToPipeline(pipe);
						if (uiSrv.notNil) { uiSrv.reattachPipe(pipe) };
						if (savedCueId.notNil) { cuelist.go(savedCueId, 0.0) };
						if (uiSrv.notNil) {
							uiSrv.notify("ok", "Audio actif : "
								++ (server.options.inDevice ?? { "Défaut système" })
								++ " @ " ++ (server.sampleRate ?? { 0 }).asInteger ++ " Hz");
							uiSrv.pushMachineInfo;
							uiSrv.pushSnapshot;
						};
						~ad[\pipe] = pipe;
						"[main] scsynth reboot complete.".postln;
					}).play(SystemClock);
				});
			}).play(SystemClock);
		};

		if (enableUiServer) {
			uiSrv = ~adCreateUiServer.value(
				server, dsp, cond, meta, pipe, router, cuelist,
				uiRecvPort, uiPushHost, uiPushPort, cuelistPath,
				machineConfig, rebootAudioFunc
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
});
)
