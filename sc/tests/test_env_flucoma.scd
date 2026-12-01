// Step 1 verification script: SuperCollider + FluCoMa environment check
// Runs headless with a silent synthetic test signal (no external soundcard required).
// Usage: /Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang sc/tests/test_env_flucoma.scd

(
var requiredClasses = [
	\FluidLoudness,
	\FluidPitch,
	\FluidSpectralShape,
	\FluidAmpSlice,
	\FluidOnsetSlice,
	\FluidMFCC,
	\FluidMelBands,
	\FluidStats,
	\FluidNoveltyFeature
];
var missingClasses;
var server = Server.default;
var oscFeatures, oscAmpOnset, oscSpecOnset;
var synth;
var framesReceived = 0;
var ampOnsets = 0;
var specOnsets = 0;
var pitchSamples = List.new;
var loudnessSamples = List.new;
var centroidSamples = List.new;
var noveltySamples = List.new;
var mfccCount = 0;
var melCount = 0;
var statsMean = nil;
var cleanup, finish;
var done = false;

cleanup = {
	oscFeatures.free;
	oscAmpOnset.free;
	oscSpecOnset.free;
	if (synth.notNil) { synth.free; synth = nil; };
};

finish = { |code, msg|
	if (done.not) {
		done = true;
		cleanup.value;
		("RESULT: " ++ msg).postln;
		if (server.serverRunning) {
			server.quit;
			// Allow brief time for scsynth to terminate cleanly before exit
			SystemClock.sched(0.3, { code.exit; nil });
		} {
			code.exit;
		};
	};
};

// 1. Check FluCoMa class compilation
"[1/4] Checking FluCoMa sclang classes...".postln;
missingClasses = requiredClasses.select { |sym| sym.asClass.isNil };
if (missingClasses.notEmpty) {
	("ERROR: Missing FluCoMa classes: " ++ missingClasses).postln;
	1.exit;
};
("OK: All " ++ requiredClasses.size ++ " core FluCoMa classes compiled.").postln;

// 2. Configure 16-channel input architecture and boot scsynth
"[2/4] Booting scsynth (numInputBusChannels = 16)...".postln;
server.options.numInputBusChannels = 16;
server.options.numOutputBusChannels = 2;
server.options.memSize = 65536;

// Safety timeout in case audio server fails to boot
SystemClock.sched(15.0, {
	if (done.not) {
		finish.value(1, "FAIL (timeout waiting for scsynth / FluCoMa test)");
	};
	nil
});

server.waitForBoot({
	var expectedInputCh = server.options.numInputBusChannels;
	("OK: scsynth booted (sampleRate=" ++ server.sampleRate
		++ ", numInputBusChannels=" ++ expectedInputCh ++ ").").postln;

	// 3. Build SynthDef exercising all core FluCoMa UGens on a synthetic pulsed 440 Hz tone
	"[3/4] Loading FluCoMa SynthDef and running synthetic signal test...".postln;

	SynthDef(\test_env_flucoma, {
		var trig, env, sig;
		var loud, pitch, shape, ampTrig, specTrig, mfcc, mel, stats, novelty;
		var replyTrig;

		// Pulsed 440 Hz tone every 0.4s (silent on audio outputs, internal analysis only)
		trig = Impulse.kr(2.5);
		env = EnvGen.kr(Env.perc(0.005, 0.28, 0.6, -4), trig);
		sig = SinOsc.ar(440, 0, env) + (SinOsc.ar(880, 0, env * 0.15));

		// Core FluCoMa analyzers (perceptive units: dB / MIDI)
		loud = FluidLoudness.kr(sig); // [loudness dB, truePeak dB]
		pitch = FluidPitch.kr(sig, unit: 1); // [pitch MIDI, confidence]
		shape = FluidSpectralShape.kr(sig, unit: 1); // [centroid, spread, skewness, kurtosis, rolloff, flatness, crest]
		ampTrig = FluidAmpSlice.ar(sig, fastRampUp: 10, fastRampDown: 200, slowRampUp: 500, slowRampDown: 500, onThreshold: 6, offThreshold: 3, floor: -60, minSliceLength: 4410);
		specTrig = FluidOnsetSlice.ar(sig, metric: \flux, threshold: 0.25, minSliceLength: 10);
		mfcc = FluidMFCC.kr(sig, numCoeffs: 13, numBands: 40);
		mel = FluidMelBands.kr(sig, numBands: 16);
		stats = FluidStats.kr(loud[0], history: 10); // [[mean], [stddev]]
		novelty = FluidNoveltyFeature.kr(sig, algorithm: 0);

		replyTrig = Impulse.kr(25);
		SendReply.kr(replyTrig, '/test/features',
			[loud[0], loud[1], pitch[0], pitch[1], shape[0], shape[5], novelty, stats[0][0], mfcc.size, mel.size]
		);
		SendReply.ar(ampTrig, '/test/onset/amp', [1]);
		SendReply.ar(specTrig, '/test/onset/spec', [1]);
	}).add;

	server.sync;

	oscFeatures = OSCFunc({ |msg|
		var vals = msg[3..];
		var ldb = vals[0];
		var pMidi = vals[2];
		var pConf = vals[3];
		var cent = vals[4];
		var nov = vals[6];
		framesReceived = framesReceived + 1;
		loudnessSamples.add(ldb);
		if (pConf > 0.5) { pitchSamples.add(pMidi) };
		centroidSamples.add(cent);
		noveltySamples.add(nov);
		statsMean = vals[7];
		mfccCount = vals[8].asInteger;
		melCount = vals[9].asInteger;
	}, '/test/features');

	oscAmpOnset = OSCFunc({ |msg|
		ampOnsets = ampOnsets + 1;
	}, '/test/onset/amp');

	oscSpecOnset = OSCFunc({ |msg|
		specOnsets = specOnsets + 1;
	}, '/test/onset/spec');

	synth = Synth(\test_env_flucoma);

	// 4. Collect 1.8 seconds of telemetry and validate results
	SystemClock.sched(1.8, {
		var maxLoud, medPitch, maxCent, ok;
		"[4/4] Validating FluCoMa output...".postln;

		maxLoud = if (loudnessSamples.notEmpty) { loudnessSamples.maxItem } { -999 };
		medPitch = if (pitchSamples.notEmpty) {
			var sorted = pitchSamples.asArray.sort;
			sorted[(sorted.size / 2).asInteger]
		} { -1 };
		maxCent = if (centroidSamples.notEmpty) { centroidSamples.maxItem } { -1 };

		("  framesReceived : " ++ framesReceived).postln;
		("  maxLoudness dB : " ++ maxLoud.round(0.01)).postln;
		("  medianPitchMIDI: " ++ medPitch.round(0.01) ++ " (expected ~69.0 for 440 Hz, n=" ++ pitchSamples.size ++ ")").postln;
		("  maxCentroidMIDI: " ++ maxCent.round(0.01)).postln;
		("  statsMean dB   : " ++ (statsMean ? -999).round(0.01)).postln;
		("  mfcc/mel bands : " ++ mfccCount ++ " / " ++ melCount).postln;
		("  ampOnsets      : " ++ ampOnsets).postln;
		("  specOnsets     : " ++ specOnsets).postln;

		ok = (framesReceived >= 20)
			and: { maxLoud > -40 }
			and: { (medPitch - 69.0).abs < 1.0 }
			and: { maxCent > 50 }
			and: { mfccCount == 13 }
			and: { melCount == 16 }
			and: { (ampOnsets >= 1) }
			and: { (specOnsets >= 1) };

		if (ok) {
			finish.value(0, "PASS - SuperCollider + FluCoMa environment verified.");
		} {
			finish.value(1, "FAIL - One or more FluCoMa checks did not meet expected thresholds.");
		};
		nil
	});
});
)
