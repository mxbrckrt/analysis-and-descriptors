// Step 4 verification suite: JSON I/O (schemaVersion 1), OSC Router anti-saturation
// (rate-limit, deadband, instant OSC Gate, priority bypass for onsets/snapshots/one-shots),
// and Cuelist Sequencer (fadeTime interpolation, one-shots, audio-conditional triggers with
// holdSec, timed auto-follow, and external UDP OSC control).
//
// Uses real local UDP sockets + headless scsynth synthetic audio (no soundcard needed).
// Usage: /Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang sc/tests/test_cuelist_osc.scd

(
var scDir = thisProcess.nowExecutingPath.dirname.dirname; // .../sc
var projectRoot = scDir.dirname;
var server = Server.default;
var mgr, cond, meta, pipe, router, cuelist;
var rxOscFuncs = List.new;
var done = false;
var failures = List.new;
var assert = { |condBool, label|
	if (condBool) {
		("  [PASS] " ++ label).postln;
	} {
		("  [FAIL] " ++ label).postln;
		failures.add(label);
	};
};
var finish = { |code, msg|
	if (done.not) {
		done = true;
		rxOscFuncs.do(_.free);
		rxOscFuncs.clear;
		if (cuelist.notNil) { cuelist.cleanup };
		if (mgr.notNil) { mgr.cleanup };
		("RESULT: " ++ msg).postln;
		if (server.serverRunning) {
			server.quit;
			SystemClock.sched(0.3, { code.exit; nil });
		} {
			code.exit;
		};
	};
};

// Load modules
[
	"synthdefs/ad_synthdefs.scd",
	"engine/dsp_manager.scd",
	"engine/conditioning.scd",
	"engine/meta_descriptors.scd",
	"engine/json_io.scd",
	"engine/osc_router.scd",
	"engine/cuelist.scd"
].do { |rel| (scDir +/+ rel).load };

// =============================================================================
// PART A: JSON TYPED PARSE / STRINGIFY ROUND-TRIP + ROUTER UNIT TESTS
// =============================================================================
"[Part A] Testing JSON I/O (schemaVersion 1) & OSC Router anti-saturation...".postln;

{
	var path = projectRoot +/+ "cues/example_show.json";
	var parsed = ~adJsonReadFile.value(path);
	var reJson = ~adJsonStringify.value(parsed, 2);
	var reparsed = ~adJsonParse.value(reJson);

	assert.value((parsed["schemaVersion"] === 1) and: { parsed["schemaVersion"].isKindOf(Integer) },
		"JSON parsed schemaVersion as Integer 1");
	assert.value(parsed["targets"][0]["enabled"] === true,
		"JSON parsed boolean true accurately");
	assert.value(parsed["cues"][0]["autoFollowSec"].isNil,
		"JSON parsed null as nil accurately");
	assert.value(parsed["cues"].size == 4,
		"example_show.json contains 4 cues");
	assert.value((reparsed["schemaVersion"] === 1) and: { reparsed["cues"].size == 4 } and: { reparsed["routes"].size == 5 },
		"JSON stringify -> parse round-trip preserved structure & types");
}.value;

// A2: OSC Router deterministic rate-limit, deadband, instant gate & priority bypass
{
	var r = ~adCreateOscRouter.value;
	var monLog = List.new;
	var fakeState;

	r.setTarget("vid", "127.0.0.1", 57299, 10.0, 0.01, true); // 10 Hz max, 0.01 deadband
	r.setRoute(Dictionary[
		"id" -> "r_loud", "ch" -> 1, "source" -> "loudnessDb", "mode" -> "rt",
		"target" -> "vid", "address" -> "/vid/loud", "gate" -> true, "outMin" -> 0.0, "outMax" -> 1.0
	]);
	r.setRoute(Dictionary[
		"id" -> "r_onset", "ch" -> 1, "source" -> "onset", "mode" -> "onset",
		"target" -> "vid", "address" -> "/vid/onset", "gate" -> true
	]);
	r.onMonitor({ |tid, addr, args, kind| monLog.add([tid, addr, args, kind]) });

	// 1. Feed 50 frames at 50 Hz (1.0 s) with steadily rising value -> 10 Hz limiter should send ~10
	50.do { |i|
		var t = i * 0.02;
		fakeState = IdentityDictionary[
			\loud -> IdentityDictionary[\loudnessDb -> IdentityDictionary[\value -> (i / 50.0)]]
		];
		r.handleFrame(1, \loud, fakeState[\loud], fakeState, t);
	};
	assert.value((r[\stats][\sentContinuous] >= 9) and: { r[\stats][\sentContinuous] <= 11 },
		"Rate-limiter (10 Hz) throttled 50 Hz stream to ~10 msgs (sent=" ++ r[\stats][\sentContinuous] ++ ", dropped=" ++ r[\stats][\droppedRate] ++ ")");

	// 2. Deadband: send constant value 0.5 ten times spaced by 0.2s -> only 1 sent!
	r.resetStats;
	10.do { |i|
		fakeState = IdentityDictionary[
			\loud -> IdentityDictionary[\loudnessDb -> IdentityDictionary[\value -> 0.5]]
		];
		r.handleFrame(1, \loud, fakeState[\loud], fakeState, 2.0 + (i * 0.2));
	};
	assert.value((r[\stats][\sentContinuous] == 1) and: { r[\stats][\droppedDeadband] == 9 },
		"Deadband dropped 9 duplicate values (sent=1, droppedDeadband=" ++ r[\stats][\droppedDeadband] ++ ")");

	// 3. Instant OSC Gate: close gate -> 0 sent; reopen -> sends immediately even for same value 0.5!
	r.resetStats;
	r.setGate("r_loud", false);
	r.handleFrame(1, \loud, fakeState[\loud], fakeState, 5.0);
	assert.value((r[\stats][\sentContinuous] == 0) and: { r[\stats][\droppedGate] == 1 },
		"Closed OSC Gate blocked emission cleanly");
	r.setGate("r_loud", true);
	r.handleFrame(1, \loud, fakeState[\loud], fakeState, 5.2);
	assert.value(r[\stats][\sentContinuous] == 1,
		"Re-opening OSC Gate resumed immediately (0 ms wake latency)");

	// 4. Priority bypass: fire 5 onsets + 1 one-shot right away on 10 Hz target -> ALL 6 send immediately!
	r.resetStats;
	5.do { r.handleOnset(1, IdentityDictionary[\loudnessDb -> -10, \grainerEnv -> 0.8], nil) };
	r.sendOneShot("vid", "/scene/load", [2], \oneshot);
	assert.value(r[\stats][\sentPriority] == 6,
		"Onsets & one-shots bypassed continuous rate-limiter (sentPriority=" ++ r[\stats][\sentPriority] ++ ")");
}.value;

// =============================================================================
// PART B: LIVE HEADLESS DSP + UDP OSC LOOPBACK + CUELIST SEQUENCER
// =============================================================================
"[Part B] Booting scsynth & testing live Cuelist Sequencer over real UDP OSC...".postln;

server.options.numInputBusChannels = 16;
server.options.numOutputBusChannels = 2;
server.options.memSize = 65536;

SystemClock.sched(25.0, {
	if (done.not) {
		finish.value(1, "FAIL (timeout during Part B live Cuelist/OSC test)");
	};
	nil
});

server.waitForBoot({
	Routine({
		var rxPort = 57210;
		var ctrlPort = 57220;
		var ctrlSender = NetAddr("127.0.0.1", ctrlPort);
		var udpReceived = IdentityDictionary[
			\scene -> List.new,
			\loud -> List.new,
			\onset -> 0,
			\pitchSnap -> List.new,
			\strobe -> List.new,
			\blackout -> List.new
		];
		var fadeSamples = List.new;
		var testProject;

		// Real UDP OSC receivers on rxPort
		rxOscFuncs.add(OSCFunc({ |msg| udpReceived[\scene].add(msg[1]) }, '/scene/load', recvPort: rxPort));
		rxOscFuncs.add(OSCFunc({ |msg| udpReceived[\loud].add(msg[1]) }, '/video/ch1/loudness', recvPort: rxPort));
		rxOscFuncs.add(OSCFunc({ |msg| udpReceived[\onset] = udpReceived[\onset] + 1 }, '/video/ch1/onset', recvPort: rxPort));
		rxOscFuncs.add(OSCFunc({ |msg| udpReceived[\pitchSnap].add(msg[1]) }, '/audio/ch1/pitch_snap', recvPort: rxPort));
		rxOscFuncs.add(OSCFunc({ |msg| udpReceived[\strobe].add(msg[1]) }, '/lights/strobe', recvPort: rxPort));
		rxOscFuncs.add(OSCFunc({ |msg| udpReceived[\blackout].add(msg[1]) }, '/scene/blackout', recvPort: rxPort));

		~adLoadSynthDefs.value(server);
		server.sync;

		mgr = ~adCreateDspManager.value(server, 16);
		mgr.init([1]);
		cond = ~adCreateConditioner.value(16);
		meta = ~adCreateMetaEngine.value(16);
		pipe = ~adAttachAnalysisPipeline.value(mgr, cond, meta);

		router = ~adCreateOscRouter.value;
		cuelist = ~adCreateCuelistEngine.value(mgr, cond, meta, router);
		cuelist.attachToPipeline(pipe);
		cuelist.enableOscControl(ctrlPort);

		// Build test show targeting our real local UDP receiver port (rxPort)
		testProject = ~adJsonReadFile.value(projectRoot +/+ "cues/example_show.json");
		testProject["targets"].do { |t| t["port"] = rxPort };
		// Speed up Cue 2 -> Cue 3 audio trigger & Cue 3 -> Cue 4 auto-follow for fast deterministic testing
		testProject["cues"][1]["fadeTime"] = 0.5;
		testProject["cues"][1]["audioTriggers"][0]["threshold"] = 0.25; // speed > 0.25 (3+ evts/s)
		testProject["cues"][1]["audioTriggers"][0]["holdSec"] = 0.35;
		testProject["cues"][2]["autoFollowSec"] = 0.55;

		cuelist.loadProjectDict(testProject);

		// Track fadeProgress to verify smooth interpolation
		cuelist.on(\fadeProgress, { |idx, p|
			if (idx == 1) { fadeSamples.add(router.getRoute("ch1_loud_video")[\outMax]) };
		});

		// 1. Recall Cue 0 (Intro): verify one-shot arrives over real UDP + loud gate open + onset gate closed
		cuelist.go("cue_1_intro");
		mgr.startTestSource(1, 0, 440.0, 2.0, 0.5);
		0.5.wait;

		assert.value(udpReceived[\scene].includes(1),
			"Cue 1 one-shot '/scene/load 1' received over real UDP");
		assert.value(udpReceived[\loud].size >= 5,
			"Cue 1 continuous loudness stream received over real UDP (n=" ++ udpReceived[\loud].size ++ ")");
		assert.value(udpReceived[\onset] == 0,
			"Cue 1 closed onset OSC Gate blocked onset packets (n=0)");

		// 2. Recall Cue 1 (Active, fadeTime = 0.5s): verify fade interpolation, onsets, pitch snapshot,
		//    and then feed faster 5 Hz pulses to fire the Audio-Conditional Trigger -> Cue 2 -> Auto-Follow -> Cue 3!
		cuelist.go("cue_2_active");
		mgr.startTestSource(1, 0, 440.0, 5.0, 0.55); // 5 Hz -> speed ~0.42 > 0.25
		0.65.wait;

		assert.value(udpReceived[\scene].includes(2),
			"Cue 2 one-shot '/scene/load 2' received over real UDP");
		assert.value((fadeSamples.size >= 5) and: { fadeSamples.any { |v| (v > 0.52) and: { v < 0.98 } } } and: { (router.getRoute("ch1_loud_video")[\outMax] - 1.0).abs < 0.01 },
			"Cue 2 fadeTime smoothly interpolated route outMax 0.5 -> 1.0 (steps=" ++ fadeSamples.size ++ ")");
		assert.value(udpReceived[\onset] >= 2,
			"Cue 2 opened onset OSC Gate delivered priority onsets over UDP (n=" ++ udpReceived[\onset] ++ ")");
		assert.value(udpReceived[\pitchSnap].size >= 1 and: { (udpReceived[\pitchSnap].last - 69.0).abs < 2.0 },
			"Cue 2 pitch snapshot received over UDP (~69 MIDI, got " ++ (udpReceived[\pitchSnap].last ? -1).round(0.1) ++ ")");

		// Wait for Audio-Conditional Trigger (Cue 2 -> Cue 3) + Timed Auto-Follow (Cue 3 -> Cue 4)
		2.0.wait;

		assert.value(udpReceived[\scene].includes(3) and: { udpReceived[\strobe].includes(1) },
			"Audio-conditional trigger fired Cue 3 (Climax) + one-shots over UDP");
		assert.value((cuelist[\currentCueId] == "cue_4_outro") and: { udpReceived[\blackout].includes(1) },
			"Timed auto-follow advanced Cue 3 -> Cue 4 (Outro) + blackout one-shot");
		assert.value(router.getRoute("ch1_loud_video")[\gate] === false,
			"Cue 4 closed all OSC Gates");

		// 3. Test external UDP OSC control (/cue/go, /cue/next, /cue/prev)
		mgr.stopTestSource(1);
		ctrlSender.sendMsg('/cue/go', "cue_1_intro", 0.0);
		0.15.wait;
		assert.value(cuelist[\currentCueId] == "cue_1_intro",
			"External UDP '/cue/go cue_1_intro' recalled Cue 1");

		ctrlSender.sendMsg('/cue/next', 0.0);
		0.15.wait;
		assert.value(cuelist[\currentCueId] == "cue_2_active",
			"External UDP '/cue/next' advanced to Cue 2");

		ctrlSender.sendMsg('/cue/prev', 0.0);
		0.15.wait;
		assert.value(cuelist[\currentCueId] == "cue_1_intro",
			"External UDP '/cue/prev' returned to Cue 1");

		// 4. Test saveFile -> verify valid JSON round-trip
		{
			var tmpSave = "/tmp/ad_test_saved_cuelist.json";
			var reloaded;
			cuelist.saveFile(tmpSave);
			reloaded = ~adJsonReadFile.value(tmpSave);
			assert.value((reloaded["schemaVersion"] === 1) and: { reloaded["cues"].size == 4 },
				"saveFile wrote valid reloadable JSON (schemaVersion=1, 4 cues)");
			File.delete(tmpSave);
		}.value;

		mgr.stopTestSource(1);

		if (failures.isEmpty) {
			finish.value(0, "PASS - All Step 4 Cuelist, Sequencer & OSC Router tests passed.");
		} {
			finish.value(1, "FAIL - " ++ failures.size ++ " check(s) failed: " ++ failures);
		};
	}).play(SystemClock);
});
)
