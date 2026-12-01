// analysis-and-descriptors — Descriptor Conditioning & Auto-Calibration ("Learn")
// Stage 2 (sclang): per-channel (1..16), per-descriptor musical conditioning.
//
// Pipeline per scalar descriptor:
//   1. Pitch-specific guard: conditional Sample & Hold (hold when pitchConf < threshold
//      or input gate closed) + median filter (3/5/7 frames) to reject octave glitches.
//   2. Optional Learn capture: records active samples into bounded buffer and computes
//      interpolated quantiles (default p05 / p95) on stopLearn() -> [inMin, inMax].
//   3. Normalization [inMin, inMax] -> [0, 1] + curve (\lin, \log, \exp, \inv) + invert
//      + output range [outMin, outMax].
//   4. Time-aware asymmetric exponential smoothing (smoothAttackMs / smoothReleaseMs).

(
~adDefaultDescriptorRanges = {
	IdentityDictionary[
		\loudnessDb     -> [-80.0, 0.0],
		\truePeakDb     -> [-80.0, 0.0],
		\loudnessDeriv  -> [-20.0, 20.0],
		\grainerEnv     -> [0.0, 1.0],
		\rmsDb          -> [-80.0, 0.0],
		\peakDb         -> [-80.0, 0.0],
		\pitchMidi      -> [24.0, 108.0],
		\pitchHz        -> [32.7, 4186.0],
		\pitchConf      -> [0.0, 1.0],
		\centroid       -> [24.0, 120.0],
		\spread         -> [0.0, 60.0],
		\skewness       -> [-4.0, 4.0],
		\kurtosis       -> [0.0, 50.0],
		\rolloffLow     -> [24.0, 120.0],
		\rolloffMid     -> [24.0, 120.0],
		\rolloffHigh    -> [24.0, 120.0],
		\flatness       -> [-80.0, 0.0],
		\crest          -> [0.0, 60.0],
		\novelty        -> [0.0, 1.0],
		\centroidDeriv  -> [-20.0, 20.0],
		\flatnessDeriv  -> [-20.0, 20.0]
	]
};

~adCreateConditioner = { |numChannels = 16|
	var cond = Environment.make;
	var defaultRanges = ~adDefaultDescriptorRanges.value;

	cond.use {
		~numChannels = numChannels;
		~channels = Array.fill(numChannels, { |i|
			var descs = IdentityDictionary.new;
			defaultRanges.keysValuesDo { |k, range|
				var isPitch = (k == \pitchMidi) or: { k == \pitchHz };
				descs[k] = IdentityDictionary[
					\inMin -> range[0],
					\inMax -> range[1],
					\outMin -> 0.0,
					\outMax -> 1.0,
					\curve -> \lin,        // \lin, \log, \exp, \inv
					\curvePower -> 2.0,    // > 0.1 (used by \log and \exp)
					\invert -> false,
					\medianSize -> if (isPitch) { 5 } { 1 }, // odd integer 1..9
					\smoothAttackMs -> if (isPitch) { 8.0 } { 10.0 },
					\smoothReleaseMs -> if (isPitch) { 25.0 } { 80.0 },
					// Runtime state
					\medianBuf -> List.new,
					\lastRaw -> nil,
					\lastNorm -> 0.0,
					\lastOut -> 0.0,
					\lastTime -> nil,
					// Learn state
					\learning -> false,
					\learnLowQ -> 0.05,
					\learnHighQ -> 0.95,
					\learnMaxSamples -> 2000,
					\learnSamples -> List.new
				];
			};
			IdentityDictionary[
				\chId -> (i + 1),
				\pitchConfThresh -> 0.65,
				\pitchUseGate -> false,
				\learnIgnoreSilent -> true,
				\learnMinLoudDb -> -75.0,
				\lastLoudDb -> -144.0,
				\lastGateOpen -> 1.0,
				\lastValidPitchMidi -> 60.0,
				\lastValidPitchHz -> 60.0.midicps,
				\hasValidPitch -> false,
				\descriptors -> descs
			]
		});

		~prCheckCh = { |self, ch|
			var idx = ch.asInteger - 1;
			if ((idx < 0) or: { idx >= self[\numChannels] }) {
				Error(("Conditioner channel out of range (1.." ++ self[\numChannels] ++ "): " ++ ch)).throw;
			};
			idx
		};

		~prGetDesc = { |self, ch, descKey|
			var idx = self.prCheckCh(ch);
			var descs = self[\channels][idx][\descriptors];
			var key = descKey.asSymbol;
			var d = descs[key];
			if (d.isNil) {
				// Auto-register custom descriptor if needed
				d = IdentityDictionary[
					\inMin -> 0.0, \inMax -> 1.0,
					\outMin -> 0.0, \outMax -> 1.0,
					\curve -> \lin, \curvePower -> 2.0, \invert -> false,
					\medianSize -> 1,
					\smoothAttackMs -> 10.0, \smoothReleaseMs -> 80.0,
					\medianBuf -> List.new,
					\lastRaw -> nil, \lastNorm -> 0.0, \lastOut -> 0.0, \lastTime -> nil,
					\learning -> false, \learnLowQ -> 0.05, \learnHighQ -> 0.95,
					\learnMaxSamples -> 2000, \learnSamples -> List.new
				];
				descs[key] = d;
			};
			d
		};

		// Linearly interpolated quantile q in [0, 1] on a non-empty Collection of numbers
		~prQuantile = { |self, list, q|
			var sorted = list.asArray.sort;
			var n = sorted.size;
			if (n == 0) {
				nil
			} {
				if (n == 1) {
					sorted[0]
				} {
					var pos = q.clip(0.0, 1.0) * (n - 1);
					var lo = pos.floor.asInteger;
					var hi = pos.ceil.asInteger;
					var frac = pos - lo;
					sorted[lo] + ((sorted[hi] - sorted[lo]) * frac)
				}
			}
		};

		// Median of a List/Array
		~prMedian = { |self, list|
			var sorted = list.asArray.sort;
			var n = sorted.size;
			if (n == 0) {
				0.0
			} {
				var mid = (n / 2).asInteger;
				if (n.odd) {
					sorted[mid]
				} {
					(sorted[mid - 1] + sorted[mid]) * 0.5
				}
			}
		};

		// Apply curve shaping to normalized t in [0, 1]
		~prApplyCurve = { |self, t, curve, power, invert|
			var p = power.max(0.1);
			var y = switch (curve.asSymbol,
				\lin, { t },
				\exp, { t.pow(p) },
				\log, { t.pow(1.0 / p) },
				\inv, { 1.0 - t },
				{ t }
			);
			if (invert.asBoolean) { y = 1.0 - y };
			y.clip(0.0, 1.0)
		};

		// Configure a descriptor's conditioning parameters
		~setDescConfig = { |self, ch, descKey, configDict|
			var d = self.prGetDesc(ch, descKey);
			configDict.keysValuesDo { |k, v|
				var sym = k.asSymbol;
				if (sym == \medianSize) {
					v = v.asInteger.clip(1, 9);
					if (v.even) { v = v + 1 };
					d[\medianBuf].clear;
				};
				d[sym] = v;
			};
			d
		};

		~setChannelConfig = { |self, ch, configDict|
			var chDict = self[\channels][self.prCheckCh(ch)];
			configDict.keysValuesDo { |k, v|
				chDict[k.asSymbol] = v;
			};
			chDict
		};

		// Process a single scalar descriptor sample -> returns IdentityDictionary[\raw, \filtered, \norm, \value]
		~processValue = { |self, ch, descKey, rawVal, now|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var d = self.prGetDesc(ch, descKey);
			var key = descKey.asSymbol;
			var val = rawVal.asFloat;
			var filtered, span, norm, curved, scaled, dt, tauMs, alpha, smoothed;
			var isLoudDesc, canLearn;

			now = now ?? { Main.elapsedTime };

			// Guard NaN / Inf
			if (val.isNaN or: { val == inf } or: { val == -inf }) {
				val = d[\lastRaw] ?? { d[\inMin] };
			};

			// 1. Optional median filter
			if (d[\medianSize] > 1) {
				var buf = d[\medianBuf];
				buf.add(val);
				while { buf.size > d[\medianSize] } { buf.removeAt(0) };
				filtered = self.prMedian(buf);
			} {
				filtered = val;
			};

			// 2. Learn capture (skip silence for non-loudness descriptors if enabled)
			if (d[\learning]) {
				isLoudDesc = [\loudnessDb, \truePeakDb, \rmsDb, \peakDb].includes(key);
				canLearn = if (chDict[\learnIgnoreSilent] and: { isLoudDesc.not }) {
					(chDict[\lastLoudDb] >= chDict[\learnMinLoudDb]) and: { chDict[\lastGateOpen] > 0.5 }
				} {
					if (isLoudDesc) { filtered > -120.0 } { true }
				};
				if (canLearn) {
					var samples = d[\learnSamples];
					if (samples.size >= d[\learnMaxSamples]) { samples.removeAt(0) };
					samples.add(filtered);
				};
			};

			// 3. Normalization + curve + output scaling
			span = (d[\inMax] - d[\inMin]);
			norm = if (span.abs < 1e-9) {
				0.5
			} {
				((filtered - d[\inMin]) / span).clip(0.0, 1.0)
			};
			curved = self.prApplyCurve(norm, d[\curve], d[\curvePower], d[\invert]);
			scaled = d[\outMin] + (curved * (d[\outMax] - d[\outMin]));

			// 4. Time-aware asymmetric exponential smoothing
			if (d[\lastTime].isNil) {
				smoothed = scaled;
			} {
				dt = (now - d[\lastTime]).clip(0.001, 0.5);
				tauMs = if (scaled >= d[\lastOut]) { d[\smoothAttackMs] } { d[\smoothReleaseMs] };
				if (tauMs <= 0.1) {
					smoothed = scaled;
				} {
					alpha = 1.0 - exp(dt.neg / (tauMs * 0.001));
					smoothed = d[\lastOut] + ((scaled - d[\lastOut]) * alpha);
				};
			};

			d[\lastRaw] = val;
			d[\lastNorm] = curved;
			d[\lastOut] = smoothed;
			d[\lastTime] = now;

			IdentityDictionary[
				\raw -> val,
				\filtered -> filtered,
				\norm -> curved,
				\value -> smoothed
			]
		};

		// Process pitch dict (\pitchMidi, \pitchHz, \pitchConf) with conditional Sample & Hold
		~processPitch = { |self, ch, pitchDict, now|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var rawMidi = pitchDict[\pitchMidi].asFloat;
			var rawHz = pitchDict[\pitchHz].asFloat;
			var conf = pitchDict[\pitchConf].asFloat;
			var gateOk = if (chDict[\pitchUseGate]) { chDict[\lastGateOpen] > 0.5 } { true };
			var valid = (conf >= chDict[\pitchConfThresh]) and: { gateOk } and: { rawMidi > 0.0 };
			var heldMidi, heldHz, resMidi, resHz, resConf;

			now = now ?? { Main.elapsedTime };

			if (valid) {
				chDict[\lastValidPitchMidi] = rawMidi;
				chDict[\lastValidPitchHz] = rawHz;
				chDict[\hasValidPitch] = true;
			};

			heldMidi = if (chDict[\hasValidPitch]) { chDict[\lastValidPitchMidi] } { rawMidi };
			heldHz = if (chDict[\hasValidPitch]) { chDict[\lastValidPitchHz] } { rawHz };

			resMidi = self.processValue(ch, \pitchMidi, heldMidi, now);
			resHz = self.processValue(ch, \pitchHz, heldHz, now);
			resConf = self.processValue(ch, \pitchConf, conf, now);

			IdentityDictionary[
				\pitchMidi -> resMidi,
				\pitchHz -> resHz,
				\pitchConf -> resConf,
				\pitchHeld -> valid.not
			]
		};

		// Process loudness frame dict from dsp_manager
		~processLoud = { |self, ch, loudDict, now|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var out = IdentityDictionary.new;
			now = now ?? { Main.elapsedTime };

			chDict[\lastLoudDb] = loudDict[\loudnessDb].asFloat;
			chDict[\lastGateOpen] = loudDict[\gateOpen].asFloat;

			[\loudnessDb, \truePeakDb, \loudnessDeriv, \grainerEnv, \rmsDb, \peakDb].do { |k|
				if (loudDict[k].notNil) {
					out[k] = self.processValue(ch, k, loudDict[k], now);
				};
			};
			out[\gateOpen] = chDict[\lastGateOpen];
			out
		};

		// Process spectral frame dict from dsp_manager
		~processSpectral = { |self, ch, specDict, now|
			var out = IdentityDictionary.new;
			now = now ?? { Main.elapsedTime };
			specDict.keysValuesDo { |k, v|
				out[k] = self.processValue(ch, k, v, now);
			};
			out
		};

		// Stateless snapshot conditioning: applies calibrated [inMin, inMax], curve, and [outMin, outMax]
		// without mutating continuous RT median buffers or exponential smoothers.
		~conditionSnapshotValue = { |self, ch, descKey, rawVal|
			var d = self.prGetDesc(ch, descKey);
			var val = rawVal.asFloat;
			var span, norm, curved, scaled;
			if (val.isNaN or: { val == inf } or: { val == -inf }) {
				val = d[\lastRaw] ?? { d[\inMin] };
			};
			span = d[\inMax] - d[\inMin];
			norm = if (span.abs < 1e-9) { 0.5 } { ((val - d[\inMin]) / span).clip(0.0, 1.0) };
			curved = self.prApplyCurve(norm, d[\curve], d[\curvePower], d[\invert]);
			scaled = d[\outMin] + (curved * (d[\outMax] - d[\outMin]));
			IdentityDictionary[
				\raw -> val,
				\norm -> curved,
				\value -> scaled
			]
		};

		~conditionSnapshotDict = { |self, ch, dict|
			var out = IdentityDictionary.new;
			dict.keysValuesDo { |k, v|
				out[k] = self.conditionSnapshotValue(ch, k, v);
			};
			out
		};

		// --- Auto-calibration "Learn" API ---

		~startLearn = { |self, ch, descKeys = nil, lowQ = 0.05, highQ = 0.95, maxSamples = 2000|
			var idx = self.prCheckCh(ch);
			var descs = self[\channels][idx][\descriptors];
			var targets = descKeys ?? { descs.keys.asArray };
			targets.do { |k|
				var d = self.prGetDesc(ch, k);
				d[\learnSamples].clear;
				d[\learnLowQ] = lowQ.clip(0.0, 0.49);
				d[\learnHighQ] = highQ.clip(0.51, 1.0);
				d[\learnMaxSamples] = maxSamples.asInteger.max(10);
				d[\learning] = true;
			};
		};

		// Stop Learn and optionally apply [p05, p95] to [inMin, inMax].
		// Returns IdentityDictionary of calibrated descriptors -> [min, max, sampleCount].
		~stopLearn = { |self, ch, apply = true, descKeys = nil|
			var idx = self.prCheckCh(ch);
			var descs = self[\channels][idx][\descriptors];
			var targets = descKeys ?? { descs.keys.asArray };
			var report = IdentityDictionary.new;

			targets.do { |k|
				var d = descs[k.asSymbol];
				if (d.notNil and: { d[\learning] }) {
					var samples = d[\learnSamples];
					d[\learning] = false;
					if (apply.asBoolean and: { samples.size >= 5 }) {
						var qLo = self.prQuantile(samples, d[\learnLowQ]);
						var qHi = self.prQuantile(samples, d[\learnHighQ]);
						if ((qHi - qLo).abs < 1e-4) {
							qLo = qLo - 0.5;
							qHi = qHi + 0.5;
						};
						d[\inMin] = qLo;
						d[\inMax] = qHi;
						report[k.asSymbol] = IdentityDictionary[
							\inMin -> qLo,
							\inMax -> qHi,
							\samples -> samples.size
						];
					};
				};
			};
			report
		};

		~resetCalibration = { |self, ch, descKeys = nil|
			var idx = self.prCheckCh(ch);
			var descs = self[\channels][idx][\descriptors];
			var targets = descKeys ?? { defaultRanges.keys.asArray };
			targets.do { |k|
				var range = defaultRanges[k.asSymbol];
				var d = descs[k.asSymbol];
				if (range.notNil and: { d.notNil }) {
					d[\inMin] = range[0];
					d[\inMax] = range[1];
					d[\learning] = false;
					d[\learnSamples].clear;
				};
			};
		};

		// Export / Import JSON-friendly calibration table for a channel
		~exportCalibration = { |self, ch|
			var idx = self.prCheckCh(ch);
			var descs = self[\channels][idx][\descriptors];
			var out = IdentityDictionary.new;
			descs.keysValuesDo { |k, d|
				out[k] = IdentityDictionary[
					\inMin -> d[\inMin],
					\inMax -> d[\inMax],
					\outMin -> d[\outMin],
					\outMax -> d[\outMax],
					\curve -> d[\curve].asString,
					\curvePower -> d[\curvePower],
					\invert -> d[\invert],
					\medianSize -> d[\medianSize],
					\smoothAttackMs -> d[\smoothAttackMs],
					\smoothReleaseMs -> d[\smoothReleaseMs]
				];
			};
			out
		};

		~importCalibration = { |self, ch, calDict|
			calDict.keysValuesDo { |k, cfg|
				var clean = IdentityDictionary.new;
				cfg.keysValuesDo { |ck, cv|
					clean[ck.asSymbol] = if (ck.asSymbol == \curve) { cv.asSymbol } { cv };
				};
				self.setDescConfig(ch, k.asSymbol, clean);
			};
		};

		~getDescState = { |self, ch, descKey|
			self.prGetDesc(ch, descKey)
		};
	};

	cond.know = true;
	cond
};
)
