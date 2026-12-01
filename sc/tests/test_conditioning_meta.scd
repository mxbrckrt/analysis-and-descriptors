// Step 3 verification suite: Conditioning (Learn quantiles, curves, asymmetric smoothing,
// pitch median + conditional S&H) + Meta-descriptors (speed/tempo/slope/variance/direction,
// rolling controllers) + full live Layer 1 -> Layer 2 DSP integration test.
//
// Usage: /Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang sc/tests/test_conditioning_meta.scd

(
var rootDir = thisProcess.nowExecutingPath.dirname.dirname; // .../sc
var server = Server.default;
var mgr, cond, meta, pipe;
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
(rootDir +/+ "synthdefs/ad_synthdefs.scd").load;
(rootDir +/+ "engine/dsp_manager.scd").load;
(rootDir +/+ "engine/conditioning.scd").load;
(rootDir +/+ "engine/meta_descriptors.scd").load;

// =============================================================================
// PART A: DETERMINISTIC UNIT TESTS (PURE SCLANG, NO AUDIO REQUIRED)
// =============================================================================
"[Part A] Running deterministic conditioning & meta-descriptor unit tests...".postln;

cond = ~adCreateConditioner.value(16);
meta = ~adCreateMetaEngine.value(16);

// A1: Learn auto-calibration (quantiles p05 / p95)
{
	var report, st, resMid;
	cond.setChannelConfig(1, IdentityDictionary[\learnIgnoreSilent -> false]);
	cond.startLearn(1, [\centroid], 0.05, 0.95);
	// Feed 0..100 linearly + 2 extreme outliers (-500, +500) to prove quantile robustness
	cond.processValue(1, \centroid, -500.0, 0.0);
	(0..100).do { |v, i|
		cond.processValue(1, \centroid, v.asFloat, (i + 1) * 0.02);
	};
	cond.processValue(1, \centroid, 500.0, 2.5);
	report = cond.stopLearn(1, true, [\centroid]);
	st = cond.getDescState(1, \centroid);

	assert.value(report[\centroid].notNil, "Learn returned calibration report for centroid");
	assert.value((st[\inMin] >= 3.0) and: { st[\inMin] <= 7.0 },
		"Learn p05 rejected -500 outlier (inMin=" ++ st[\inMin].round(0.01) ++ ", expected ~5)");
	assert.value((st[\inMax] >= 93.0) and: { st[\inMax] <= 97.0 },
		"Learn p95 rejected +500 outlier (inMax=" ++ st[\inMax].round(0.01) ++ ", expected ~95)");

	// Reset smoother & check midpoint normalization
	cond.setDescConfig(1, \centroid, IdentityDictionary[\smoothAttackMs -> 0.0, \smoothReleaseMs -> 0.0]);
	resMid = cond.processValue(1, \centroid, 50.0, 3.0);
	assert.value((resMid[\value] - 0.5).abs < 0.03,
		"Calibrated centroid midpoint 50.0 mapped near 0.5 (got " ++ resMid[\value].round(0.001) ++ ")");
}.value;

// A2: Curves (\lin, \exp, \log, \inv) + export/import calibration round-trip
{
	var vLin, vExp, vLog, vInv, exported, cond2;
	cond.setDescConfig(2, \novelty, IdentityDictionary[
		\inMin -> 0.0, \inMax -> 10.0, \smoothAttackMs -> 0.0, \smoothReleaseMs -> 0.0, \curvePower -> 2.0
	]);

	cond.setDescConfig(2, \novelty, IdentityDictionary[\curve -> \lin, \invert -> false]);
	vLin = cond.processValue(2, \novelty, 5.0, 1.0)[\value];

	cond.setDescConfig(2, \novelty, IdentityDictionary[\curve -> \exp, \invert -> false]);
	vExp = cond.processValue(2, \novelty, 5.0, 1.02)[\value];

	cond.setDescConfig(2, \novelty, IdentityDictionary[\curve -> \log, \invert -> false]);
	vLog = cond.processValue(2, \novelty, 5.0, 1.04)[\value];

	cond.setDescConfig(2, \novelty, IdentityDictionary[\curve -> \inv, \invert -> false]);
	vInv = cond.processValue(2, \novelty, 2.5, 1.06)[\value];

	assert.value((vLin - 0.5).abs < 1e-4, "Curve \\lin at 0.5 == 0.5 (got " ++ vLin.round(0.001) ++ ")");
	assert.value((vExp - 0.25).abs < 1e-4, "Curve \\exp (pow=2) at 0.5 == 0.25 (got " ++ vExp.round(0.001) ++ ")");
	assert.value((vLog - 0.7071).abs < 1e-3, "Curve \\log (pow=2) at 0.5 == 0.707 (got " ++ vLog.round(0.001) ++ ")");
	assert.value((vInv - 0.75).abs < 1e-4, "Curve \\inv at 0.25 == 0.75 (got " ++ vInv.round(0.001) ++ ")");

	exported = cond.exportCalibration(2);
	cond2 = ~adCreateConditioner.value(16);
	cond2.importCalibration(2, exported);
	assert.value((cond2.getDescState(2, \novelty)[\inMax] == 10.0) and: { cond2.getDescState(2, \novelty)[\curve] == \inv },
		"Calibration export/import round-trip preserved ranges & curve");
}.value;

// A3: Asymmetric smoothing (fast attack 10ms vs slow release 200ms)
{
	var upVal, downVal;
	cond.setDescConfig(3, \grainerEnv, IdentityDictionary[
		\inMin -> 0.0, \inMax -> 1.0,
		\smoothAttackMs -> 10.0, \smoothReleaseMs -> 200.0
	]);
	cond.processValue(3, \grainerEnv, 0.0, 0.0);
	upVal = cond.processValue(3, \grainerEnv, 1.0, 0.02)[\value];   // 20ms rise (>86% toward 1.0)
	// Jump to 1.0 first, then step down for 20ms
	cond.processValue(3, \grainerEnv, 1.0, 0.20);
	cond.processValue(3, \grainerEnv, 1.0, 0.40);
	downVal = cond.processValue(3, \grainerEnv, 0.0, 0.42)[\value]; // 20ms fall (still >0.85!)

	assert.value(upVal > 0.8, "Asymmetric attack (10ms) rose quickly in 20ms (got " ++ upVal.round(0.01) ++ ")");
	assert.value(downVal > 0.85, "Asymmetric release (200ms) decayed slowly in 20ms (got " ++ downVal.round(0.01) ++ ")");
}.value;

// A4: Pitch Median Filter (rejects octave spike) + Conditional Sample & Hold
{
	var resGlitch, resHeld;
	cond.setChannelConfig(4, IdentityDictionary[\pitchConfThresh -> 0.7]);
	cond.setDescConfig(4, \pitchMidi, IdentityDictionary[\medianSize -> 5, \smoothAttackMs -> 0.0, \smoothReleaseMs -> 0.0]);

	// Feed 4 valid 69.0 frames + 1 wild octave glitch 81.0
	4.do { |i|
		cond.processPitch(4, IdentityDictionary[\pitchMidi -> 69.0, \pitchHz -> 440.0, \pitchConf -> 0.95], i * 0.02);
	};
	resGlitch = cond.processPitch(4, IdentityDictionary[\pitchMidi -> 81.0, \pitchHz -> 880.0, \pitchConf -> 0.95], 0.08);
	assert.value((resGlitch[\pitchMidi][\filtered] - 69.0).abs < 0.01,
		"Pitch median(5) rejected single-frame octave glitch 81->69 (got " ++ resGlitch[\pitchMidi][\filtered] ++ ")");

	// Now feed garbage pitch with low confidence (0.2 < 0.7) -> S&H must hold last valid pitch
	resHeld = cond.processPitch(4, IdentityDictionary[\pitchMidi -> 12.0, \pitchHz -> 16.0, \pitchConf -> 0.2], 0.10);
	assert.value(resHeld[\pitchHeld] and: { (resHeld[\pitchMidi][\filtered] - 69.0).abs < 0.01 },
		"Pitch conditional S&H held valid pitch during low confidence (held=" ++ resHeld[\pitchHeld] ++ ", val=" ++ resHeld[\pitchMidi][\filtered] ++ ")");
}.value;

// A5: Meta-descriptors — Onset Speed / Tempo / Slope / Variance / Decay
{
	var stSteady, stAccel, stDecay;
	meta.setSpeedConfig(1, IdentityDictionary[\history -> 7, \densityWindowSec -> 2.0, \maxDensityHz -> 10.0, \slewMs -> 100.0]);

	// Steady 120 BPM (0.5 s IOI = 2 evts/s)
	6.do { |i| stSteady = meta.pushOnset(1, i * 0.5) };
	assert.value((stSteady[\tempoBpm] - 120.0).abs < 1.0,
		"Steady 0.5s IOI estimated 120 BPM (got " ++ stSteady[\tempoBpm].round(0.1) ++ ")");
	assert.value(stSteady[\speedVariance] < 0.05,
		"Steady pulse had near-zero speedVariance (got " ++ stSteady[\speedVariance].round(0.001) ++ ")");

	// Accelerando: 0.40 -> 0.30 -> 0.20 -> 0.12 -> 0.08 s IOIs
	{
		var t = 3.0;
		[0.40, 0.30, 0.20, 0.12, 0.08].do { |dt|
			t = t + dt;
			stAccel = meta.pushOnset(1, t);
		};
	}.value;
	assert.value((stAccel[\speedSlope] > 0.55) and: { stAccel[\speedDirection] == 1 },
		"Accelerando produced rising speedSlope > 0.55 & direction=1 (slope=" ++ stAccel[\speedSlope].round(0.01) ++ ")");
	assert.value(stAccel[\speedVariance] > 0.2,
		"Accelerando produced elevated speedVariance (got " ++ stAccel[\speedVariance].round(0.01) ++ ")");

	// Silence decay: tick 3 seconds later -> density == 0, speed decays toward 0
	10.do { |k| stDecay = meta.updateSpeedTick(1, 6.5 + (k * 0.15)) };
	assert.value((stDecay[\onsetDensity] == 0.0) and: { stDecay[\speed] < 0.05 },
		"Silence smoothly decayed onsetDensity & speed toward 0 (density=" ++ stDecay[\onsetDensity] ++ ", speed=" ++ stDecay[\speed].round(0.001) ++ ")");
}.value;

// A6: Meta-descriptors — Rolling Controllers (mean, slope, variance, direction)
{
	var stRise, stFall, stOsc;
	meta.trackController(2, \loudness, 10, 8.0, 3.0);

	// Rising ramp 0.1 -> 0.9
	10.do { |i| stRise = meta.pushController(2, \loudness, 0.1 + (i * 0.08)) };
	assert.value((stRise[\slope] > 0.65) and: { stRise[\direction] == 1 } and: { (stRise[\mean] - 0.46).abs < 0.02 },
		"Controller rising ramp: slope>0.65, dir=1, mean~0.46 (slope=" ++ stRise[\slope].round(0.01) ++ ", mean=" ++ stRise[\mean].round(0.02) ++ ")");

	// Falling ramp 0.9 -> 0.1
	10.do { |i| stFall = meta.pushController(2, \loudness, 0.9 - (i * 0.08)) };
	assert.value((stFall[\slope] < 0.35) and: { stFall[\direction] == 0 },
		"Controller falling ramp: slope<0.35, dir=0 (slope=" ++ stFall[\slope].round(0.01) ++ ")");

	// High-variance oscillation 0.1 / 0.9 alternating
	10.do { |i| stOsc = meta.pushController(2, \loudness, if (i.even) { 0.1 } { 0.9 }) };
	assert.value(stOsc[\variance] > 0.7,
		"Controller oscillation produced high variance > 0.7 (got " ++ stOsc[\variance].round(0.01) ++ ")");
}.value;

// =============================================================================
// PART B: LIVE HEADLESS DSP -> CONDITIONING -> META PIPELINE INTEGRATION
// =============================================================================
"[Part B] Booting scsynth to test full live Layer 1 -> Layer 2 pipeline...".postln;

server.options.numInputBusChannels = 16;
server.options.numOutputBusChannels = 2;
server.options.memSize = 65536;

SystemClock.sched(20.0, {
	if (done.not) {
		finish.value(1, "FAIL (timeout during Part B live integration)");
	};
	nil
});

server.waitForBoot({
	Routine({
		var condLive, metaLive;
		var liveFrames = 0, liveOnsets = 0, liveSnaps = 0;
		var learnReport, chSt;

		~adLoadSynthDefs.value(server);
		server.sync;

		mgr = ~adCreateDspManager.value(server, 16);
		mgr.init([1]);

		condLive = ~adCreateConditioner.value(16);
		metaLive = ~adCreateMetaEngine.value(16);
		pipe = ~adAttachAnalysisPipeline.value(mgr, condLive, metaLive);

		pipe.on(\frame, { |ch, streamSym, data, st|
			if (ch == 1) { liveFrames = liveFrames + 1 };
		});
		pipe.on(\onset, { |ch, evt, spd|
			if (ch == 1) { liveOnsets = liveOnsets + 1 };
		});
		pipe.on(\snapshot, { |ch, snapSym, data|
			if (ch == 1) { liveSnaps = liveSnaps + 1 };
		});

		// Inject a pulsed 440 Hz tone at 3 Hz (~180 BPM) into channel 1 and run Learn
		mgr.setParam(1, \onsetMode, 0);
		mgr.setParam(1, \grainerGain, 4.0);
		mgr.setParam(1, \grainerThresh, 30.0);
		mgr.setParam(1, \antibisMs, 150.0);
		mgr.startTestSource(1, 0, 440.0, 3.0, 0.5);

		condLive.startLearn(1, [\loudnessDb, \centroid, \pitchMidi]);
		1.8.wait;
		learnReport = condLive.stopLearn(1, true, [\loudnessDb, \centroid, \pitchMidi]);
		0.3.wait;

		chSt = pipe.getChannelState(1);

		assert.value(liveFrames >= 100, "Live pipeline processed >= 100 conditioned RT frames (got " ++ liveFrames ++ ")");
		assert.value(liveOnsets >= 4, "Live pipeline processed >= 4 onsets into meta speed (got " ++ liveOnsets ++ ")");
		assert.value(liveSnaps >= 4, "Live pipeline processed >= 4 stateless snapshots (got " ++ liveSnaps ++ ")");
		assert.value(learnReport[\loudnessDb].notNil and: { learnReport[\centroid].notNil },
			"Live Learn calibrated loudnessDb & centroid from real FluCoMa stream");
		assert.value(chSt[\speed].notNil and: { (chSt[\speed][\tempoBpm] - 180.0).abs < 25.0 } and: { chSt[\speed][\onsetDensity] > 1.5 },
			"Live meta speed tracked 3Hz pulses (tempo=" ++ chSt[\speed][\tempoBpm].round(0.1) ++ " BPM, density=" ++ chSt[\speed][\onsetDensity].round(0.01) ++ " evts/s)");
		assert.value(chSt[\controllers][\loudness].notNil and: { chSt[\controllers][\centroid].notNil },
			"Live rolling controllers active for loudness & centroid");

		mgr.stopTestSource(1);

		if (failures.isEmpty) {
			finish.value(0, "PASS - All Step 3 Conditioning & Meta-Descriptor tests passed.");
		} {
			finish.value(1, "FAIL - " ++ failures.size ++ " check(s) failed: " ++ failures);
		};
	}).play(SystemClock);
});
)
