// Step 2 verification suite: 16-channel DSP core, 3 onset detectors, antibis/proba,
// perceptive FluCoMa descriptors (RT + Onset Snapshot), and granular DSP Bypass.
//
// Runs 100% headless using internal synthetic test signals (no external soundcard required).
// Usage: /Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang sc/tests/test_dsp_core.scd

(
var rootDir = thisProcess.nowExecutingPath.dirname.dirname; // .../sc
var server = Server.default;
var mgr;
var done = false;
var failures = List.new;
var assert = { |cond, label|
	if (cond) {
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

server.options.numInputBusChannels = 16;
server.options.numOutputBusChannels = 2;
server.options.memSize = 65536;
server.options.numAudioBusChannels = 1024;
server.options.numControlBusChannels = 16384;

SystemClock.sched(25.0, {
	if (done.not) {
		finish.value(1, "FAIL (timeout running DSP core test suite)");
	};
	nil
});

server.waitForBoot({
	Routine({
		var counts, pitchSamples, snapPitchSamples, snapSpecSamples;
		var loudCountBefore, pitchCountBefore, specCountBefore;
		var cpuAll16, cpuSingle;

		"[Step 2] Registering SynthDefs and initializing 16-channel DSP Manager...".postln;
		~adLoadSynthDefs.value(server);
		server.sync;

		mgr = ~adCreateDspManager.value(server, 16);
		mgr.init([1]);

		// Telemetry counters
		counts = IdentityDictionary[
			\loud -> Array.fill(16, 0),
			\onset -> Array.fill(16, 0),
			\pitch -> Array.fill(16, 0),
			\spectral -> Array.fill(16, 0),
			\mfcc -> Array.fill(16, 0),
			\mel -> Array.fill(16, 0),
			\snapPitch -> Array.fill(16, 0),
			\snapSpec -> Array.fill(16, 0),
			\snapMfcc -> Array.fill(16, 0),
			\snapMel -> Array.fill(16, 0)
		];
		pitchSamples = List.new;
		snapPitchSamples = List.new;
		snapSpecSamples = List.new;

		mgr.on(\loud, { |ch, d| counts[\loud][ch - 1] = counts[\loud][ch - 1] + 1 });
		mgr.on(\onset, { |ch, d| counts[\onset][ch - 1] = counts[\onset][ch - 1] + 1 });
		mgr.on(\pitch, { |ch, d|
			counts[\pitch][ch - 1] = counts[\pitch][ch - 1] + 1;
			if ((ch == 1) and: { d[\pitchConf] > 0.6 }) { pitchSamples.add(d[\pitchMidi]) };
		});
		mgr.on(\spectral, { |ch, d| counts[\spectral][ch - 1] = counts[\spectral][ch - 1] + 1 });
		mgr.on(\mfcc, { |ch, d| counts[\mfcc][ch - 1] = counts[\mfcc][ch - 1] + 1 });
		mgr.on(\mel, { |ch, d| counts[\mel][ch - 1] = counts[\mel][ch - 1] + 1 });
		mgr.on(\snapshotPitch, { |ch, d|
			counts[\snapPitch][ch - 1] = counts[\snapPitch][ch - 1] + 1;
			if (ch == 1) { snapPitchSamples.add(d) };
		});
		mgr.on(\snapshotSpectral, { |ch, d|
			counts[\snapSpec][ch - 1] = counts[\snapSpec][ch - 1] + 1;
			if (ch == 1) { snapSpecSamples.add(d) };
		});
		mgr.on(\snapshotMfcc, { |ch, d| counts[\snapMfcc][ch - 1] = counts[\snapMfcc][ch - 1] + 1 });
		mgr.on(\snapshotMel, { |ch, d| counts[\snapMel][ch - 1] = counts[\snapMel][ch - 1] + 1 });

		// ---------------------------------------------------------------------
		// TEST 1: Detector 0 (Grainer Env) + RT & Onset Snapshot + MFCC/Mel
		// ---------------------------------------------------------------------
		"[Test 1] Detector 0 (Grainer Env) + RT/Snapshot descriptors + MFCC/Mel...".postln;
		mgr.setBlockActive(1, \mfccMel, true);
		mgr.setParam(1, \onsetMode, 0);
		mgr.setParam(1, \grainerGain, 4.0);
		mgr.setParam(1, \grainerThresh, 35.0);
		mgr.setParam(1, \antibisMs, 150.0);
		mgr.setParam(1, \proba, 100.0);
		mgr.setParam(1, \snapshotDelayMs, 20.0);
		mgr.startTestSource(1, 0, 440.0, 2.5, 0.5);

		1.6.wait;

		{
			var medPitch = if (pitchSamples.notEmpty) {
				var arr = pitchSamples.asArray.sort;
				arr[(arr.size / 2).asInteger]
			} { -1 };
			var lastSpec = mgr.getChannel(1)[\latest][\spectral];
			var lastSnapPitch = if (snapPitchSamples.notEmpty) { snapPitchSamples.last } { nil };
			var lastSnapSpec = if (snapSpecSamples.notEmpty) { snapSpecSamples.last } { nil };

			assert.value(counts[\onset][0] >= 3, "Grainer Env fired >= 3 onsets (got " ++ counts[\onset][0] ++ ")");
			assert.value((medPitch - 69.0).abs < 1.0, "RT Pitch MIDI near 69.0 for 440 Hz (got " ++ medPitch.round(0.01) ++ ")");
			assert.value(counts[\snapPitch][0] >= 2, "Onset Snapshot Pitch fired >= 2 times (got " ++ counts[\snapPitch][0] ++ ")");
			assert.value(lastSnapPitch.notNil and: { (lastSnapPitch[\pitchMidi] - 69.0).abs < 1.5 },
				"Snapshot Pitch MIDI accurate (got " ++ (lastSnapPitch !? { lastSnapPitch[\pitchMidi].round(0.01) } ?? { "nil" }) ++ ")");
			assert.value(lastSpec.notNil and: { lastSpec[\rolloffLow] <= lastSpec[\rolloffMid] } and: { lastSpec[\rolloffMid] <= lastSpec[\rolloffHigh] },
				"SpectralShape 3 rolloffs ordered low <= mid <= high ("
				++ (lastSpec !? { [lastSpec[\rolloffLow], lastSpec[\rolloffMid], lastSpec[\rolloffHigh]].round(0.1) } ?? { "nil" }) ++ ")");
			assert.value(counts[\snapSpec][0] >= 2 and: { lastSnapSpec.notNil },
				"Onset Snapshot Spectral fired (got " ++ counts[\snapSpec][0] ++ ")");
			assert.value(counts[\mfcc][0] >= 10 and: { mgr.getChannel(1)[\latest][\mfcc].size == 13 },
				"MFCC RT active with 13 coeffs (frames=" ++ counts[\mfcc][0] ++ ")");
			assert.value(counts[\mel][0] >= 10 and: { mgr.getChannel(1)[\latest][\mel].size == 16 },
				"MelBands RT active with 16 bands (frames=" ++ counts[\mel][0] ++ ")");
			assert.value(counts[\snapMfcc][0] >= 2 and: { counts[\snapMel][0] >= 2 },
				"Snapshot MFCC/Mel fired (mfcc=" ++ counts[\snapMfcc][0] ++ ", mel=" ++ counts[\snapMel][0] ++ ")");
		}.value;

		// ---------------------------------------------------------------------
		// TEST 2: Shared antibis lockout + Bernoulli proba = 0%
		// ---------------------------------------------------------------------
		"[Test 2] Shared antibis lockout (200 ms on 25 Hz bursts) & proba = 0%...".postln;
		mgr.setParam(1, \slideAttackMs, 2.0);
		mgr.setParam(1, \slideDecayMs, 4.0);
		mgr.setParam(1, \antibisMs, 200.0);
		mgr.setParam(1, \proba, 100.0);
		mgr.startTestSource(1, 3, 440.0, 25.0, 0.6); // 25 bursts/sec
		0.15.wait; // settle
		counts[\onset][0] = 0;
		1.0.wait;
		assert.value((counts[\onset][0] >= 3) and: { counts[\onset][0] <= 6 },
			"antibis 200ms limited 25Hz bursts to 3..6 onsets/s (got " ++ counts[\onset][0] ++ ")");

		mgr.setParam(1, \proba, 0.0);
		0.1.wait;
		counts[\onset][0] = 0;
		0.6.wait;
		assert.value(counts[\onset][0] == 0,
			"proba 0% suppressed all onsets (got " ++ counts[\onset][0] ++ ")");

		// ---------------------------------------------------------------------
		// TEST 3: Detector 1 (FluidAmpSlice) on sustained + transient signal
		// ---------------------------------------------------------------------
		"[Test 3] Detector 1 (FluidAmpSlice) on sustained bed + transients...".postln;
		mgr.setParam(1, \onsetMode, 1);
		mgr.setParam(1, \antibisMs, 150.0);
		mgr.setParam(1, \proba, 100.0);
		mgr.startTestSource(1, 1, 220.0, 2.5, 0.6);
		0.15.wait;
		counts[\onset][0] = 0;
		1.3.wait;
		assert.value(counts[\onset][0] >= 2,
			"FluidAmpSlice detected transients on sustained bed (got " ++ counts[\onset][0] ++ ")");

		// ---------------------------------------------------------------------
		// TEST 4: Detector 2 (FluidOnsetSlice) on legato timbral/pitch changes
		// ---------------------------------------------------------------------
		"[Test 4] Detector 2 (FluidOnsetSlice) on legato timbral jumps...".postln;
		mgr.setParam(1, \onsetMode, 2);
		mgr.setParam(1, \onsetMetric, 5); // \cosine: detects bidirectional legato pitch/timbre shifts
		mgr.setParam(1, \specThresh, 0.25);
		mgr.setParam(1, \antibisMs, 120.0);
		mgr.startTestSource(1, 2, 330.0, 2.5, 0.5);
		0.2.wait;
		counts[\onset][0] = 0;
		1.4.wait;
		assert.value(counts[\onset][0] >= 2,
			"FluidOnsetSlice detected legato spectral changes (got " ++ counts[\onset][0] ++ ")");

		mgr.stopTestSource(1);

		// ---------------------------------------------------------------------
		// TEST 5: Granular DSP Bypass (per-block & per-channel) + 16-ch stress
		// ---------------------------------------------------------------------
		"[Test 5] Granular DSP Bypass (block & channel) + 16-channel CPU check...".postln;
		mgr.setBlockActive(1, \pitch, false);
		mgr.setBlockActive(1, \mfccMel, false);
		server.sync;
		0.15.wait;
		loudCountBefore = counts[\loud][0];
		pitchCountBefore = counts[\pitch][0];
		specCountBefore = counts[\spectral][0];
		0.4.wait;
		assert.value((counts[\loud][0] > loudCountBefore) and: { counts[\spectral][0] > specCountBefore },
			"Loudness & Spectral kept running when Pitch/MFCC bypassed");
		assert.value(counts[\pitch][0] == pitchCountBefore,
			"Pitch block sent 0 frames while bypassed (delta=" ++ (counts[\pitch][0] - pitchCountBefore) ++ ")");

		// Bypass entire channel 1, verify silence, then re-enable and verify Pitch stays bypassed!
		mgr.setChannelActive(1, false);
		0.15.wait;
		loudCountBefore = counts[\loud][0];
		specCountBefore = counts[\spectral][0];
		0.35.wait;
		assert.value((counts[\loud][0] == loudCountBefore) and: { counts[\spectral][0] == specCountBefore },
			"Whole channel 1 sent 0 frames when bypassed");

		mgr.setChannelActive(1, true);
		0.15.wait;
		loudCountBefore = counts[\loud][0];
		pitchCountBefore = counts[\pitch][0];
		0.35.wait;
		assert.value((counts[\loud][0] > loudCountBefore) and: { counts[\pitch][0] == pitchCountBefore },
			"Re-enabling channel 1 resumed Loudness while preserving Pitch bypass");

		// Measure single-channel CPU vs all 16 channels active simultaneously (Pitch + Spectral on)
		cpuSingle = server.avgCPU;
		(1..16).do { |ch|
			mgr.setBlockActive(ch, \pitch, true);
			mgr.setBlockActive(ch, \spectral, true);
			mgr.setBlockActive(ch, \mfccMel, false);
			mgr.setChannelActive(ch, true);
		};
		0.8.wait;
		cpuAll16 = server.avgCPU;
		("  CPU (1 ch active) : " ++ cpuSingle.round(0.1) ++ "% | CPU (16 ch Pitch+Spectral active) : " ++ cpuAll16.round(0.1) ++ "%").postln;
		assert.value((0..15).every { |i| counts[\loud][i] >= 5 },
			"All 16 independent channels produced RT telemetry simultaneously");
		assert.value(cpuAll16 < 80.0,
			"16 simultaneous channels within safe CPU headroom (" ++ cpuAll16.round(0.1) ++ "%)");

		// Final verdict
		if (failures.isEmpty) {
			finish.value(0, "PASS - All Step 2 DSP Core tests passed.");
		} {
			finish.value(1, "FAIL - " ++ failures.size ++ " check(s) failed: " ++ failures);
		};
	}).play(SystemClock);
});
)
