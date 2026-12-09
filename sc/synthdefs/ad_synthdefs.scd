// analysis-and-descriptors — Modular 16-channel DSP SynthDefs (Stage 1: scsynth)
//
// Each input channel (1..16) owns a private Group and private Buses, running up to
// 5 modular SynthDefs in series so heavy analysis blocks can be individually bypassed
// via `.run(false)` without freeing or recreating nodes:
//   1. \ad_preproc     : Input select (SoundIn / internal bus), analysis gain, HPF, soft gate
//   2. \ad_onset_loud  : FluidLoudness + 3 onset detectors (Grainer Env / AmpSlice / OnsetSlice)
//                        with shared antibis (lockout ms) & proba (Bernoulli %)
//   3. \ad_pitch       : FluidPitch (MIDI + Hz + Confidence), RT + Onset Snapshot
//   4. \ad_spectral    : FluidSpectralShape (centroid/spread/skewness/kurtosis/3 rolloffs/
//                        flatness/crest) + FluidNoveltyFeature, RT + Onset Snapshot
//   5. \ad_mfcc_mel    : FluidMFCC (13) + FluidMelBands (16), RT + Onset Snapshot (opt.)
//
// Units convention (Data Knot / FluCoMa):
//   - Amplitudes, loudness, flatness, crest : dB
//   - Pitch, centroid, spread, rolloffs     : MIDI (logarithmic frequency scale)

(
~adLoadSynthDefs = { |server|
	server = server ?? { Server.default };

	// -------------------------------------------------------------------------
	// 1. PRE-PROCESSING: source select, analysis gain, HPF, hysteresis noise gate
	// -------------------------------------------------------------------------
	SynthDef(\ad_preproc, {
		arg inBus = 0,          // hardware input index (0..15)
			extBus = 0,         // private internal test/injection audio bus
			useExtBus = 0,      // 0 = SoundIn.ar(inBus), 1 = In.ar(extBus)
			rawBus = 0,         // output audio bus: gain + HPF (pre-gate, for onset detectors)
			sigBus = 0,         // output audio bus: gated signal (for pitch / spectral)
			preBus = 0,         // output control bus (3 ch): [rmsDb, peakDb, gateOpen]
			analysisGainDb = 0.0,
			hpfFreq = 40.0,
			hpfBypass = 0,
			lpfFreq = 18000.0,
			lpfBypass = 1,
			gateThreshDb = -90.0,
			gateHystDb = 3.0,
			gateAttackMs = 2.0,
			gateReleaseMs = 80.0;

		var src, gained, hpfSig, filtered, amp, rmsDb, peakDb;
		var openThresh, closeThresh, gateState, gateEnv, gatedSig;

		src = Select.ar(useExtBus.clip(0, 1), [
			SoundIn.ar(inBus),
			In.ar(extBus, 1)
		]);

		gained = src * analysisGainDb.clip(-36.0, 48.0).dbamp;
		hpfSig = Select.ar(hpfBypass.clip(0, 1), [
			HPF.ar(gained, hpfFreq.clip(15.0, 2000.0)),
			gained
		]);
		filtered = Select.ar(lpfBypass.clip(0, 1), [
			LPF.ar(hpfSig, lpfFreq.clip(120.0, 20000.0)),
			hpfSig
		]);

		// Fast level metering for gate & input bargraphs
		amp = Amplitude.kr(filtered, 0.005, 0.05);
		rmsDb = amp.max(1e-6).ampdb;
		peakDb = PeakFollower.kr(filtered, 0.995).max(1e-6).ampdb;

		// Hysteresis noise gate (Schmidt trigger in dB)
		openThresh = gateThreshDb.clip(-120.0, 0.0);
		closeThresh = (openThresh - gateHystDb.clip(0.0, 24.0)).max(-120.0);
		gateState = Schmidt.kr(rmsDb, closeThresh, openThresh);
		// Bypass gate cleanly when threshold <= -119 dB
		gateState = Select.kr(openThresh <= -119.0, [gateState, 1.0]);
		gateEnv = LagUD.ar(
			K2A.ar(gateState),
			(gateAttackMs.clip(0.2, 500.0) * 0.001),
			(gateReleaseMs.clip(1.0, 5000.0) * 0.001)
		);
		gatedSig = filtered * gateEnv;

		Out.ar(rawBus, filtered);
		Out.ar(sigBus, gatedSig);
		Out.kr(preBus, [rmsDb, peakDb, gateState]);
	}).add;

	// -------------------------------------------------------------------------
	// 2. LOUDNESS + 3 ONSET DETECTORS + SHARED ANTIBIS & PROBA
	// -------------------------------------------------------------------------
	SynthDef(\ad_onset_loud, {
		arg chId = 1,           // 1..16 logical channel index
			rawBus = 0,         // pre-gate HPF+gain audio bus
			preBus = 0,         // [rmsDb, peakDb, gateOpen]
			onsetTrigBus = 0,   // 1-ch control bus carrying validated onset trigger
			loudBus = 0,        // 4-ch control bus: [loudnessDb, truePeakDb, loudDeriv, grainerEnv]
			replyRate = 50.0,   // continuous RT telemetry rate (Hz)
			rtEnabled = 1,      // 0/1 toggle for RT SendReply

			// Onset mode selection: 0 = grainerEnv, 1 = FluidAmpSlice, 2 = FluidOnsetSlice
			onsetMode = 0,
			onsetUseGate = 0,   // 1 = mask onsets when preproc gate is closed
			antibisMs = 150.0,  // shared refractory lockout (0..10000 ms)
			proba = 100.0,      // shared Bernoulli gate (0..100 %)

			// Detector 0: Grainer Envelope Threshold (port of grainer.gendsp)
			grainerGain = 4.0,      // 1..10 envelope tracking sensitivity
			grainerThresh = 40.0,   // 0..100 %
			grainerHyst = 2.0,      // 0..25 % hysteresis below threshold
			slideAttackMs = 5.0,    // 0.1..500 ms
			slideDecayMs = 50.0,    // 0.1..5000 ms

			// Detector 1: FluidAmpSlice (differential amplitude)
			ampFastUp = 10,
			ampFastDown = 200,
			ampSlowUp = 500,
			ampSlowDown = 500,
			ampOnThresh = 6.0,
			ampOffThresh = 3.0,
			ampFloor = -60.0,
			ampMinSlice = 4410,
			ampHpf = 85.0,

			// Detector 2: FluidOnsetSlice (spectral)
			onsetMetric = 2,        // 0..9 (2 = \flux)
			specThresh = 0.5,
			specMinSlice = 10,
			specFilterSize = 5,
			specFrameDelta = 0;

		var sig, preVals, rmsDb, peakDb, gateOpen;
		var loud, loudDb, truePeakDb, loudDeriv;
		var inLevel, attSec, decSec, grainerEnv, effThresh, effOffThresh, grainerState, grainerTrig;
		var ampTrig, specTrig, rawTrig;
		var lockDur, lockedGate, lockedTrig, rnd, passProb, finalTrig, finalTrigKr;
		var replyTrig;

		sig = In.ar(rawBus, 1);
		preVals = In.kr(preBus, 3);
		rmsDb = preVals[0];
		peakDb = preVals[1];
		gateOpen = preVals[2];

		// Perceptive loudness (dB + True Peak dB) + derivative
		loud = FluidLoudness.kr(sig, kWeighting: 1, truePeak: 1, windowSize: 1024, hopSize: 512);
		loudDb = loud[0].max(-144.0);
		truePeakDb = loud[1].max(-144.0);
		loudDeriv = HPZ1.kr(loudDb).clip(-40.0, 40.0);

		// --- Detector 0: Grainer Envelope Threshold (faithful port of grainer.gendsp) ---
		// In grainer.gendsp: alpha = 1 / samps => 1-pole time constant tau = ms / 1000.
		// SC LagUD uses 60dB decay time = ln(1000) * tau ~= 6.907755 * tau.
		inLevel = sig.abs * grainerGain.clip(1.0, 10.0);
		attSec = (slideAttackMs.clip(0.1, 500.0) * 0.001 * 6.907755).max(SampleDur.ir);
		decSec = (slideDecayMs.clip(0.1, 5000.0) * 0.001 * 6.907755).max(SampleDur.ir);
		grainerEnv = LagUD.ar(inLevel, attSec, decSec);

		effThresh = (grainerThresh.clip(0.0, 100.0) * 0.01);
		effOffThresh = (effThresh - (grainerHyst.clip(0.0, 25.0) * 0.01)).max(0.0);
		grainerState = Schmidt.ar(grainerEnv, effOffThresh, effThresh);
		grainerTrig = (HPZ1.ar(grainerState) > 0);

		// --- Detector 1: FluidAmpSlice ---
		ampTrig = FluidAmpSlice.ar(
			sig,
			fastRampUp: ampFastUp,
			fastRampDown: ampFastDown,
			slowRampUp: ampSlowUp,
			slowRampDown: ampSlowDown,
			onThreshold: ampOnThresh,
			offThreshold: ampOffThresh,
			floor: ampFloor,
			minSliceLength: ampMinSlice,
			highPassFreq: ampHpf
		);

		// --- Detector 2: FluidOnsetSlice ---
		specTrig = FluidOnsetSlice.ar(
			sig,
			metric: onsetMetric,
			threshold: specThresh,
			minSliceLength: specMinSlice,
			filterSize: specFilterSize,
			frameDelta: specFrameDelta,
			windowSize: 1024,
			hopSize: 512
		);

		// Select active detector + optional gate masking
		rawTrig = Select.ar(onsetMode.clip(0, 2), [grainerTrig, ampTrig, specTrig]);
		rawTrig = rawTrig * Select.ar(onsetUseGate.clip(0, 1), [DC.ar(1), K2A.ar(gateOpen)]);

		// Shared refractory lockout (antibis in ms)
		lockDur = antibisMs.clip(0.0, 10000.0) * 0.001;
		lockedGate = Trig1.ar(rawTrig, lockDur.max(SampleDur.ir));
		lockedTrig = Select.ar(lockDur > 0.0, [
			rawTrig > 0,
			HPZ1.ar(lockedGate) > 0
		]);

		// Shared Bernoulli stochastic gate (proba 0..100 %)
		rnd = TRand.ar(0.0, 100.0, lockedTrig);
		passProb = ((proba >= 100.0) + ((proba > 0.0) * (rnd < proba))) > 0;
		finalTrig = (lockedTrig > 0) * passProb;

		// Audio-rate trigger -> reliable control-rate trigger (never misses intra-block impulse)
		finalTrigKr = T2K.kr(finalTrig);
		Out.kr(onsetTrigBus, finalTrigKr);
		Out.kr(loudBus, [loudDb, truePeakDb, loudDeriv, A2K.kr(grainerEnv)]);

		// Immediate onset notification (bypasses continuous rate-limiter)
		SendReply.ar(finalTrig, '/ad/dsp/onset', [
			chId,
			onsetMode,
			loudDb,
			truePeakDb,
			grainerEnv,
			gateOpen
		]);

		// Continuous RT loudness & metering telemetry
		replyTrig = Impulse.kr(replyRate.clip(1.0, 200.0)) * (rtEnabled > 0);
		SendReply.kr(replyTrig, '/ad/dsp/loud', [
			chId,
			loudDb,
			truePeakDb,
			loudDeriv,
			A2K.kr(grainerEnv),
			rmsDb,
			peakDb,
			gateOpen
		]);
	}).add;

	// -------------------------------------------------------------------------
	// 3. PITCH BLOCK (heavy, independently bypassable via .run(false))
	//    Supports:
	//      0 = FluidPitch Cepstrum (2048)
	//      1 = FluidPitch Harmonic Product Spectrum (2048)
	//      2 = FluidPitch YinFFT (2048 — better low-register cello/bass tracking)
	//      3 = SC Pitch.kr (Autocorrelation + built-in median filter + clarity)
	//      4 = Tartini.kr MPM (auto-enabled if SC3-plugins is installed; else SC Pitch)
	// -------------------------------------------------------------------------
	SynthDef(\ad_pitch, {
		arg chId = 1,
			sigBus = 0,
			onsetTrigBus = 0,
			pitchBus = 0,          // 3-ch control bus: [pitchMidi, pitchHz, pitchConf]
			replyRate = 50.0,
			rtEnabled = 1,
			snapshotEnabled = 1,
			snapshotDelayMs = 15.0,
			pitchAlgo = 2,         // 0=Cepstrum, 1=HPS, 2=YinFFT, 3=SC Pitch, 4=Tartini(if installed)
			pitchMinFreq = 20.0,
			pitchMaxFreq = 10000.0;

		var sig, fPitch, fMidi, fConf;
		var scPitch, scFreq, scMidi, scClar, scInRange;
		var tPitch, tMidi, tClar, tInRange;
		var hasTartini = 'Tartini'.asClass.notNil;
		var modeSel, pitchMidi, pitchConf, pitchHz;
		var onsetTrig, snapTrig, snapVals, replyTrig;

		sig = In.ar(sigBus, 1);

		// A) FluCoMa FluidPitch (windowSize 2048 -> clean down to ~47 Hz / cello C2)
		fPitch = FluidPitch.kr(
			sig,
			algorithm: pitchAlgo.clip(0, 2),
			minFreq: pitchMinFreq,
			maxFreq: pitchMaxFreq,
			unit: 1,               // MIDI
			windowSize: 2048,
			hopSize: 512,
			fftSize: 2048,
			maxFFTSize: 4096
		);
		fMidi = fPitch[0];
		fConf = fPitch[1];

		// B) Native SuperCollider Pitch.kr (Autocorrelation + 7-frame median + clarity)
		scPitch = Pitch.kr(
			sig,
			initFreq: 220.0,
			minFreq: 40.0,
			maxFreq: 4000.0,
			execFreq: 100.0,
			maxBinsPerOctave: 24,
			median: 7,
			ampThreshold: 0.005,
			peakThreshold: 0.5,
			downSample: 1,
			clar: 1
		);
		scFreq = scPitch[0].max(1.0);
		scInRange = (scFreq >= pitchMinFreq) * (scFreq <= pitchMaxFreq);
		scMidi = scFreq.cpsmidi;
		scClar = scPitch[1].clip(0.0, 1.0) * scInRange;

		// C) Optional Tartini (MPM from SC3-plugins) when installed
		if (hasTartini) {
			tPitch = 'Tartini'.asClass.kr(sig, threshold: 0.93, n: 2048, k: 0, overlap: 1536, smallCutoff: 0.5);
			tInRange = (tPitch[0] >= pitchMinFreq) * (tPitch[0] <= pitchMaxFreq);
			tMidi = tPitch[0].max(1.0).cpsmidi;
			tClar = tPitch[1].clip(0.0, 1.0) * tInRange;
		} {
			tMidi = scMidi;
			tClar = scClar;
		};

		// Mode index: 0 = FluidPitch (0..2), 1 = SC Pitch (3), 2 = Tartini (4)
		modeSel = Select.kr(pitchAlgo.round.clip(0, 4), [0, 0, 0, 1, 2]);
		pitchMidi = Select.kr(modeSel, [fMidi, scMidi, tMidi]);
		pitchConf = Select.kr(modeSel, [fConf, scClar, tClar]);
		pitchHz = pitchMidi.midicps;

		Out.kr(pitchBus, [pitchMidi, pitchHz, pitchConf]);

		// Continuous RT telemetry
		replyTrig = Impulse.kr(replyRate.clip(1.0, 200.0)) * (rtEnabled > 0);
		SendReply.kr(replyTrig, '/ad/dsp/pitch', [
			chId, pitchMidi, pitchHz, pitchConf
		]);

		// Onset-triggered snapshot (latched after optional attack settling delay)
		onsetTrig = In.kr(onsetTrigBus, 1);
		snapTrig = TDelay.kr(onsetTrig, snapshotDelayMs.clip(0.0, 250.0) * 0.001) * (snapshotEnabled > 0);
		snapVals = Latch.kr([pitchMidi, pitchHz, pitchConf], snapTrig);
		SendReply.kr(snapTrig, '/ad/dsp/snapshot/pitch', [
			chId, snapVals[0], snapVals[1], snapVals[2]
		]);
	}).add;

	// -------------------------------------------------------------------------
	// 4. SPECTRAL SHAPE + NOVELTY BLOCK (heavy, independently bypassable)
	// -------------------------------------------------------------------------
	SynthDef(\ad_spectral, {
		arg chId = 1,
			sigBus = 0,
			onsetTrigBus = 0,
			spectralBus = 0,       // 12-ch control bus
			replyRate = 50.0,
			rtEnabled = 1,
			snapshotEnabled = 1,
			snapshotDelayMs = 15.0,
			specMinFreq = 20.0,
			specMaxFreq = 20000.0,
			noveltyAlgo = 0;       // 0=spectrum, 1=mfcc, 2=chroma, 3=pitch, 4=loudness

		var sig, shape, rolloffLow, rolloffMid, novelty;
		var centroid, spread, skewness, kurtosis, rolloffHigh, flatness, crest;
		var centroidDeriv, flatnessDeriv, allVals;
		var onsetTrig, snapTrig, snapVals, replyTrig;

		sig = In.ar(sigBus, 1);

		// Main 7 spectral moments in perceptive units (MIDI / dB)
		shape = FluidSpectralShape.kr(
			sig,
			minFreq: specMinFreq,
			maxFreq: specMaxFreq,
			rolloffPercent: 95,
			unit: 1,
			power: 0,
			windowSize: 1024,
			hopSize: 512
		);
		centroid = shape[0];
		spread = shape[1];
		skewness = shape[2];
		kurtosis = shape[3];
		rolloffHigh = shape[4];
		flatness = shape[5].max(-144.0);
		crest = shape[6].max(-144.0);

		// Additional Data Knot style rolloffs (5% low / 50% mid)
		rolloffLow = FluidSpectralShape.kr(
			sig, select: [\rolloff],
			minFreq: specMinFreq, maxFreq: specMaxFreq,
			rolloffPercent: 5, unit: 1, power: 0,
			windowSize: 1024, hopSize: 512
		);
		rolloffMid = FluidSpectralShape.kr(
			sig, select: [\rolloff],
			minFreq: specMinFreq, maxFreq: specMaxFreq,
			rolloffPercent: 50, unit: 1, power: 0,
			windowSize: 1024, hopSize: 512
		);

		novelty = FluidNoveltyFeature.kr(
			sig,
			algorithm: noveltyAlgo,
			kernelSize: 3,
			filterSize: 1,
			windowSize: 1024,
			hopSize: 512
		);

		centroidDeriv = HPZ1.kr(centroid).clip(-40.0, 40.0);
		flatnessDeriv = HPZ1.kr(flatness).clip(-40.0, 40.0);

		allVals = [
			centroid, spread, skewness, kurtosis,
			rolloffLow, rolloffMid, rolloffHigh,
			flatness, crest, novelty,
			centroidDeriv, flatnessDeriv
		];
		Out.kr(spectralBus, allVals);

		// Continuous RT telemetry
		replyTrig = Impulse.kr(replyRate.clip(1.0, 200.0)) * (rtEnabled > 0);
		SendReply.kr(replyTrig, '/ad/dsp/spectral', [chId] ++ allVals);

		// Onset-triggered snapshot
		onsetTrig = In.kr(onsetTrigBus, 1);
		snapTrig = TDelay.kr(onsetTrig, snapshotDelayMs.clip(0.0, 250.0) * 0.001) * (snapshotEnabled > 0);
		snapVals = Latch.kr(allVals, snapTrig);
		SendReply.kr(snapTrig, '/ad/dsp/snapshot/spectral', [chId] ++ snapVals);
	}).add;

	// -------------------------------------------------------------------------
	// 5. MFCC + MELBANDS BLOCK (optional heavy block, bypassed by default)
	// -------------------------------------------------------------------------
	SynthDef(\ad_mfcc_mel, {
		arg chId = 1,
			sigBus = 0,
			onsetTrigBus = 0,
			replyRate = 30.0,
			rtEnabled = 1,
			snapshotEnabled = 1,
			snapshotDelayMs = 15.0,
			mfccMinFreq = 20.0,
			mfccMaxFreq = 20000.0,
			mfccStartCoeff = 1,
			melScale = 0;          // 0 = linear amplitude, 1 = dB

		var sig, mfcc, mel;
		var onsetTrig, snapTrig, snapMfcc, snapMel, replyTrig;

		sig = In.ar(sigBus, 1);

		// 13 MFCC coefficients (startCoeff: 1 skips energy c0, matching Data Knot timbre focus)
		mfcc = FluidMFCC.kr(
			sig,
			numCoeffs: 13,
			numBands: 40,
			startCoeff: mfccStartCoeff.clip(0, 1),
			minFreq: mfccMinFreq.clip(20.0, 5000.0),
			maxFreq: mfccMaxFreq.clip(500.0, 20000.0),
			windowSize: 1024,
			hopSize: 512
		);

		// 16 normalized Mel bands
		mel = FluidMelBands.kr(
			sig,
			numBands: 16,
			minFreq: mfccMinFreq.clip(20.0, 5000.0),
			maxFreq: mfccMaxFreq.clip(500.0, 20000.0),
			normalize: 1,
			scale: melScale.clip(0, 1),
			windowSize: 1024,
			hopSize: 512
		);

		replyTrig = Impulse.kr(replyRate.clip(1.0, 100.0)) * (rtEnabled > 0);
		SendReply.kr(replyTrig, '/ad/dsp/mfcc', [chId] ++ mfcc);
		SendReply.kr(replyTrig, '/ad/dsp/mel', [chId] ++ mel);

		onsetTrig = In.kr(onsetTrigBus, 1);
		snapTrig = TDelay.kr(onsetTrig, snapshotDelayMs.clip(0.0, 250.0) * 0.001) * (snapshotEnabled > 0);
		snapMfcc = Latch.kr(mfcc, snapTrig);
		snapMel = Latch.kr(mel, snapTrig);
		SendReply.kr(snapTrig, '/ad/dsp/snapshot/mfcc', [chId] ++ snapMfcc);
		SendReply.kr(snapTrig, '/ad/dsp/snapshot/mel', [chId] ++ snapMel);
	}).add;

	// -------------------------------------------------------------------------
	// 6. SYNTHETIC TEST SOURCE & AUDIO FILE PLAYER (silent at audio outputs)
	// -------------------------------------------------------------------------
	SynthDef(\ad_file_player, {
		arg outBus = 0,
			bufnum = 0,
			amp = 0.85,
			rate = 1.0,
			loop = 1;
		var sig = PlayBuf.ar(1, bufnum, BufRateScale.kr(bufnum) * rate, loop: loop);
		Out.ar(outBus, sig * amp);
	}).add;
	SynthDef(\ad_test_source, {
		arg outBus = 0,
			mode = 0,       // 0 = pulsed pitched tone, 1 = sustained + step, 2 = legato pitch/timbre change, 3 = rapid double hits
			freq = 440.0,
			rate = 2.0,
			amp = 0.5;

		var sig;
		var trig0 = Impulse.kr(rate);
		var env0 = EnvGen.kr(Env.perc(0.003, 0.25, amp, -4), trig0);
		var sig0 = (SinOsc.ar(freq) + (SinOsc.ar(freq * 2) * 0.2)) * env0;

		// Mode 1: sustained bed with periodic dynamic transients (good for FluidAmpSlice)
		var trig1 = Impulse.kr(rate);
		var env1 = 0.12 + EnvGen.kr(Env.perc(0.003, 0.15, amp * 0.85, -4), trig1);
		var sig1 = Saw.ar(freq, env1 * 0.5);

		// Mode 2: constant-amplitude legato timbral/pitch jumps (good for FluidOnsetSlice)
		var stepTrig = Impulse.kr(rate);
		var stepIdx = Stepper.kr(stepTrig, 0, 0, 3, 1);
		var stepFreq = Select.kr(stepIdx, [freq, freq * 1.5, freq * 2.0, freq * 1.25]);
		var stepCutoff = Select.kr(stepIdx, [600, 3500, 900, 6000]);
		var sig2 = RLPF.ar(Saw.ar(stepFreq, amp * 0.6), stepCutoff, 0.3);

		// Mode 3: rapid bursts every 0.04s (25 Hz) to stress-test antibis lockout
		var trig3 = Impulse.kr(25.0);
		var env3 = EnvGen.kr(Env.perc(0.002, 0.025, amp, -4), trig3);
		var sig3 = SinOsc.ar(freq, 0, env3);

		sig = Select.ar(mode.clip(0, 3), [sig0, sig1, sig2, sig3]);
		Out.ar(outBus, sig);
	}).add;

	// -------------------------------------------------------------------------
	// 7. ULTRA-LIGHTWEIGHT HARDWARE INPUT SIGNAL METER (16-ch block, ~0.1% CPU)
	//    Monitors raw physical inputs (SoundIn / Dante / audio interface) even
	//    on bypassed strips so operators immediately see which inputs carry audio.
	// -------------------------------------------------------------------------
	SynthDef(\ad_hw_meter_16, {
		arg blockIdx = 0, startBus = 0, rate = 10;
		var sigs = In.ar(NumOutputBuses.ir + startBus, 16);
		var dbs = sigs.collect { |ch|
			Amplitude.kr(ch, 0.01, 0.14).max(1e-6).ampdb.clip(-120.0, 6.0)
		};
		SendReply.kr(Impulse.kr(rate), '/ad/hw_levels', [blockIdx] ++ dbs);
	}).add;

	"[ad_synthdefs] Registered 7 SynthDefs (ad_preproc, ad_onset_loud, ad_pitch, ad_spectral, ad_mfcc_mel, ad_test_source, ad_hw_meter_16).".postln;
};
)
