// analysis-and-descriptors — Headless Engine Entrypoint (SuperCollider)
//
// Boots scsynth (16 independent audio input channels), loads all DSP, conditioning,
// meta-descriptor, OSC routing, and Cuelist sequencer modules, and loads a JSON Cuelist.
// Can run 100% headless (no browser/UI required), controlled via OSC/MIDI or Cuelist triggers.
//
// Usage:
//   /Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang sc/main.scd
// Or evaluate in SuperCollider IDE; exposes global handle `~ad`.

(
var scDir = thisProcess.nowExecutingPath.dirname;
var projectRoot = scDir.dirname;
var cfg = ~adConfig ?? { IdentityDictionary.new };
var server = cfg[\server] ?? { Server.default };
var numChannels = (cfg[\numChannels] ?? { 16 }).asInteger;
var cuelistPath = cfg[\cuelistPath] ?? { projectRoot +/+ "cues/example_show.json" };
var oscControlPort = cfg[\oscControlPort]; // nil -> NetAddr.langPort (57120)
var enableUiServer = (cfg[\enableUiServer] ?? { true }).asBoolean;
var uiRecvPort = (cfg[\uiRecvPort] ?? { 57121 }).asInteger;
var uiPushHost = (cfg[\uiPushHost] ?? { "127.0.0.1" }).asString;
var uiPushPort = (cfg[\uiPushPort] ?? { 57122 }).asInteger;
var enableMidi = (cfg[\enableMidi] ?? { false }).asBoolean;
var initialCue = cfg[\initialCue] ?? { 0 };

// Load all engine modules
[
	"synthdefs/ad_synthdefs.scd",
	"engine/dsp_manager.scd",
	"engine/conditioning.scd",
	"engine/meta_descriptors.scd",
	"engine/json_io.scd",
	"engine/osc_router.scd",
	"engine/cuelist.scd",
	"engine/ui_server.scd"
].do { |relPath|
	(scDir +/+ relPath).load;
};

// Configure 16-channel input architecture
server.options.numInputBusChannels = numChannels;
server.options.numOutputBusChannels = (cfg[\numOutputBusChannels] ?? { 2 }).asInteger;
server.options.memSize = (cfg[\memSize] ?? { 65536 }).asInteger;
server.options.numAudioBusChannels = 1024;
server.options.numControlBusChannels = 16384;

server.waitForBoot({
	Routine({
		var dsp, cond, meta, pipe, router, cuelist, uiSrv;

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
			if (initialCue.notNil and: { cuelist[\cues].notEmpty }) {
				cuelist.go(initialCue);
			};
		} {
			("WARNING [main]: Cuelist file not found: " ++ cuelistPath).postln;
		};

		cuelist.enableOscControl(oscControlPort);
		if (enableMidi) { cuelist.enableMidiControl(true) };

		if (enableUiServer) {
			uiSrv = ~adCreateUiServer.value(
				server, dsp, cond, meta, pipe, router, cuelist,
				uiRecvPort, uiPushHost, uiPushPort, cuelistPath
			);
			uiSrv.start;
		};

		~ad = IdentityDictionary[
			\server -> server,
			\dsp -> dsp,
			\cond -> cond,
			\meta -> meta,
			\pipe -> pipe,
			\router -> router,
			\cuelist -> cuelist,
			\ui -> uiSrv,
			\cleanup -> {
				if (uiSrv.notNil) { uiSrv.cleanup };
				cuelist.cleanup;
				dsp.cleanup;
			}
		];

		"[main] analysis-and-descriptors headless engine ready.".postln;
		("[main] Active Cue: " ++ (cuelist[\currentCueId] ?? { "none" })
			++ " | OSC control port: " ++ (oscControlPort ?? { NetAddr.langPort })).postln;
	}).play(SystemClock);
});
)
