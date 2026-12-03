// analysis-and-descriptors — Musical Meta-Descriptors Engine & Layer 1 -> Layer 2 Pipeline
// Stage 2 (sclang): inspired by Data Knot `dk.speed` & `dk.controllers`.
//
// Per-channel (1..16) rolling meta-descriptors:
//   1. Onset Speed / Density Tracker (`speed`):
//        onsetDensity (evts/s), speed (0..1 slewed), tempoBpm (30..300),
//        tempoNorm (0..1), speedSlope (0..1, 0.5=steady), speedVariance (0..1),
//        speedDirection (0|1), timeSinceOnset (s)
//   2. Rolling Controller Stats (`controllers` — default: \loudness, \centroid, extensible):
//        normalized (0..1), mean (0..1), slope (0..1, 0.5=flat),
//        variance (0..1), direction (0|1)
//
// Also provides `~adAttachAnalysisPipeline` to wire `dsp_manager` -> `conditioning` -> `meta_engine`
// into unified per-channel callbacks for Stage 3 (Cuelist / Sequencer / OSC Router).

(
~adCreateMetaEngine = { |numChannels = 16|
	var meta = Environment.make;

	meta.use {
		~numChannels = numChannels;
		~channels = Array.fill(numChannels, { |i|
			var mkController = { |winSize = 15|
				IdentityDictionary[
					\windowSize -> winSize,
					\slopeGain -> 8.0,
					\varianceGain -> 3.0,
					\slopeDeadband -> 0.02,
					\buf -> List.new,
					\state -> IdentityDictionary[
						\normalized -> 0.0,
						\mean -> 0.0,
						\slope -> 0.5,
						\variance -> 0.0,
						\direction -> 0
					]
				]
			};

			IdentityDictionary[
				\chId -> (i + 1),
				// Speed / onset density & phrasing config & runtime
				\speedCfg -> IdentityDictionary[
					\history -> 7,             // IOI window size (Data Knot default: 7)
					\densityWindowSec -> 2.0,  // sliding window for onset density (evts/s)
					\maxDensityHz -> 12.0,     // density corresponding to speed = 1.0
					\slewMs -> 500.0,          // smoothing time constant (ms)
					\tempoMinBpm -> 30.0,
					\tempoMaxBpm -> 240.0,
					\slopeDeadband -> 0.02,
					\phraseThreshDb -> -45.0,  // loudness threshold (dB) for active playing vs silence
					\phraseHoldSec -> 0.6      // hangover (s) so tiny breaths don't split a phrase
				],
				\onsetTimes -> List.new,
				\iois -> List.new,
				\instRates -> List.new,
				\lastOnsetTime -> nil,
				\lastTickTime -> nil,
				\speedState -> IdentityDictionary[
					\onsetDensity -> 0.0,
					\speed -> 0.0,
					\tempoBpm -> 0.0,
					\tempoNorm -> 0.0,
					\speedSlope -> 0.5,
					\speedVariance -> 0.0,
					\speedDirection -> 0,
					\timeSinceOnset -> 999.0
				],
				// High-level musical meta-descriptors (v2)
				\lastMusicalTick -> nil,
				\lastAboveThreshTime -> nil,
				\phraseStartTime -> nil,
				\silenceStartTime -> nil,
				\dutyBuf -> List.new,          // recent 0/1 frames (~4s) for dutyCycle
				\pitchBuf -> List.new,         // recent reliable MIDI pitches for contour/range/stability
				\lastMfcc -> nil,
				\mfccFlux -> 0.0,
				\lastPitchConf -> 0.0,
				\lastFlatNorm -> 0.5,
				\lastCentNorm -> 0.0,
				\lastCentVar -> 0.0,
				\lastNovNorm -> 0.0,
				\musicalState -> IdentityDictionary[
					\phraseActive -> 0,
					\phraseDuration -> 0.0,
					\phraseDurationSec -> 0.0,
					\silenceDuration -> 0.0,
					\silenceDurationSec -> 0.0,
					\dutyCycle -> 0.0,
					\rhythmicRegularity -> 0.0,
					\melodicContour -> 0.5,
					\pitchRange -> 0.0,
					\pitchRangeSemitones -> 0.0,
					\pitchStability -> 1.0,
					\tonality -> 0.0,
					\timbreFlux -> 0.0,
					\musicalEnergy -> 0.0
				],
				// Rolling controller trackers (default: loudness & centroid)
				\controllers -> IdentityDictionary[
					\loudness -> mkController.value(15),
					\centroid -> mkController.value(15)
				]
			]
		});

		// Shared multi-strip Ensemble state across active channels
		~ensembleState = IdentityDictionary[
			\ensembleVoices -> 0.0,
			\ensembleVoicesCount -> 0,
			\ensembleActiveStrips -> 1,
			\ensembleEnergy -> 0.0,
			\ensembleDensity -> 0.0
		];

		~prCheckCh = { |self, ch|
			var idx = ch.asInteger - 1;
			if ((idx < 0) or: { idx >= self[\numChannels] }) {
				Error(("MetaEngine channel out of range (1.." ++ self[\numChannels] ++ "): " ++ ch)).throw;
			};
			idx
		};

		// Ordinary Least Squares slope of y[0..n-1] vs x = 0..n-1 (change per step)
		~prLinearSlope = { |self, list|
			var n = list.size;
			if (n < 2) {
				0.0
			} {
				var xMean = (n - 1) * 0.5;
				var yMean = list.sum / n;
				var num = 0.0, den = 0.0;
				n.do { |k|
					var dx = k - xMean;
					num = num + (dx * (list[k] - yMean));
					den = den + (dx * dx);
				};
				if (den <= 1e-12) { 0.0 } { num / den }
			}
		};

		// Sample standard deviation of a Collection
		~prStdDev = { |self, list, mean|
			var n = list.size;
			if (n < 2) {
				0.0
			} {
				var sumSq = 0.0;
				mean = mean ?? { list.sum / n };
				list.do { |v|
					var d = v - mean;
					sumSq = sumSq + (d * d);
				};
				(sumSq / n).sqrt
			}
		};

		~prMedian = { |self, list|
			var sorted = list.asArray.sort;
			var n = sorted.size;
			if (n == 0) {
				0.0
			} {
				var mid = (n / 2).asInteger;
				if (n.odd) { sorted[mid] } { (sorted[mid - 1] + sorted[mid]) * 0.5 }
			}
		};

		~setSpeedConfig = { |self, ch, cfgDict|
			var cfg = self[\channels][self.prCheckCh(ch)][\speedCfg];
			cfgDict.keysValuesDo { |k, v| cfg[k.asSymbol] = v };
			cfg
		};

		// Register or configure a rolling controller tracker for any descriptor name
		~trackController = { |self, ch, name, windowSize = 15, slopeGain = 8.0, varianceGain = 3.0|
			var idx = self.prCheckCh(ch);
			var sym = name.asSymbol;
			var ctrls = self[\channels][idx][\controllers];
			var c = ctrls[sym];
			if (c.isNil) {
				c = IdentityDictionary[
					\windowSize -> windowSize.asInteger.clip(3, 200),
					\slopeGain -> slopeGain.asFloat,
					\varianceGain -> varianceGain.asFloat,
					\slopeDeadband -> 0.02,
					\buf -> List.new,
					\state -> IdentityDictionary[
						\normalized -> 0.0,
						\mean -> 0.0,
						\slope -> 0.5,
						\variance -> 0.0,
						\direction -> 0
					]
				];
				ctrls[sym] = c;
			} {
				c[\windowSize] = windowSize.asInteger.clip(3, 200);
				c[\slopeGain] = slopeGain.asFloat;
				c[\varianceGain] = varianceGain.asFloat;
			};
			c
		};

		// Record a validated onset event at time `now` (seconds)
		~pushOnset = { |self, ch, now|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var cfg = chDict[\speedCfg];
			var st = chDict[\speedState];
			var iois = chDict[\iois];
			var rates = chDict[\instRates];
			var onsetTimes = chDict[\onsetTimes];
			var maxHist = cfg[\history].asInteger.max(2);

			now = now ?? { Main.elapsedTime };
			onsetTimes.add(now);

			if (chDict[\lastOnsetTime].notNil) {
				var ioi = (now - chDict[\lastOnsetTime]).clip(0.015, 5.0);
				var instRate = 1.0 / ioi;
				iois.add(ioi);
				while { iois.size > maxHist } { iois.removeAt(0) };

				rates.add((instRate / cfg[\maxDensityHz]).clip(0.0, 1.5));
				while { rates.size > maxHist } { rates.removeAt(0) };

				// Tempo from median IOI
				{
					var medIoi = self.prMedian(iois);
					var bpm = (60.0 / medIoi.max(0.05)).clip(cfg[\tempoMinBpm], 300.0);
					var tempoNorm = ((bpm - cfg[\tempoMinBpm]) / (cfg[\tempoMaxBpm] - cfg[\tempoMinBpm])).clip(0.0, 1.0);
					var meanIoi = iois.sum / iois.size;
					var stdIoi = self.prStdDev(iois, meanIoi);
					var cv = if (meanIoi > 1e-6) { (stdIoi / meanIoi) } { 0.0 };
					var rawSlope = self.prLinearSlope(rates);
					var slopeNorm = (0.5 + (0.5 * tanh(rawSlope * 4.0))).clip(0.0, 1.0);

					st[\tempoBpm] = bpm;
					st[\tempoNorm] = tempoNorm;
					st[\speedVariance] = (cv * 1.5).clip(0.0, 1.0);
					st[\speedSlope] = slopeNorm;
					if (slopeNorm > (0.5 + cfg[\slopeDeadband])) {
						st[\speedDirection] = 1;
					} {
						if (slopeNorm < (0.5 - cfg[\slopeDeadband])) {
							st[\speedDirection] = 0;
						};
					};
				}.value;
			};

			chDict[\lastOnsetTime] = now;
			self.updateSpeedTick(ch, now)
		};

		// Periodic update so onset density & slewed speed smoothly decay during silence
		~updateSpeedTick = { |self, ch, now|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var cfg = chDict[\speedCfg];
			var st = chDict[\speedState];
			var onsetTimes = chDict[\onsetTimes];
			var winSec = cfg[\densityWindowSec].max(0.2);
			var cutoff, density, targetSpeed, dt, slewSec, alpha;

			now = now ?? { Main.elapsedTime };
			cutoff = now - winSec;

			// Prune onsets older than the density window
			while { onsetTimes.notEmpty and: { onsetTimes[0] < cutoff } } {
				onsetTimes.removeAt(0);
			};

			density = onsetTimes.size / winSec;
			targetSpeed = (density / cfg[\maxDensityHz].max(0.5)).clip(0.0, 1.0);

			if (chDict[\lastTickTime].isNil) {
				st[\speed] = targetSpeed;
			} {
				dt = (now - chDict[\lastTickTime]).clip(0.001, 1.0);
				slewSec = (cfg[\slewMs].max(1.0) * 0.001);
				alpha = 1.0 - exp(dt.neg / slewSec);
				st[\speed] = st[\speed] + ((targetSpeed - st[\speed]) * alpha);
			};

			st[\onsetDensity] = density;
			st[\timeSinceOnset] = if (chDict[\lastOnsetTime].notNil) {
				(now - chDict[\lastOnsetTime]).max(0.0)
			} {
				999.0
			};

			// If silent beyond window, gently pull slope back to neutral (0.5)
			if (onsetTimes.isEmpty and: { st[\speed] < 0.02 }) {
				st[\speedSlope] = 0.5;
				st[\speedDirection] = 0;
			};

			chDict[\lastTickTime] = now;
			st
		};

		// Push a normalized (0..1) descriptor value into its rolling controller tracker
		~pushController = { |self, ch, name, normValue|
			var idx = self.prCheckCh(ch);
			var c = self[\channels][idx][\controllers][name.asSymbol];
			var val = normValue.asFloat.clip(0.0, 1.0);
			var buf, st, mean, std, rawSlope, slopeNorm;

			if (c.isNil) {
				c = self.trackController(ch, name);
			};

			buf = c[\buf];
			st = c[\state];
			buf.add(val);
			while { buf.size > c[\windowSize] } { buf.removeAt(0) };

			mean = buf.sum / buf.size;
			std = self.prStdDev(buf, mean);
			rawSlope = self.prLinearSlope(buf);
			slopeNorm = (0.5 + (0.5 * tanh(rawSlope * c[\slopeGain]))).clip(0.0, 1.0);

			st[\normalized] = val;
			st[\mean] = mean.clip(0.0, 1.0);
			st[\slope] = slopeNorm;
			st[\variance] = (std * c[\varianceGain]).clip(0.0, 1.0);
			if (slopeNorm > (0.5 + c[\slopeDeadband])) {
				st[\direction] = 1;
			} {
				if (slopeNorm < (0.5 - c[\slopeDeadband])) {
					st[\direction] = 0;
				};
			};
			st
		};

		// --- High-Level Musical Meta-Descriptors (v2) ---

		// Called on every \loud frame: updates Phrasing/Silence, Duty Cycle, Rhythmic Regularity & Global Musical Energy
		~updateMusicalLoud = { |self, ch, loudRawDb, loudNorm, now|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var cfg = chDict[\speedCfg];
			var ms = chDict[\musicalState];
			var sp = chDict[\speedState];
			var threshDb = (cfg[\phraseThreshDb] ?? { -45.0 }).asFloat;
			var holdSec = (cfg[\phraseHoldSec] ?? { 0.6 }).asFloat.max(0.05);
			var above = loudRawDb.asFloat >= threshDb;
			var wasActive = ms[\phraseActive] > 0;
			var isActive, dt, slewSec, alpha, targetEnergy, regTarget;

			now = now ?? { Main.elapsedTime };
			if (above) { chDict[\lastAboveThreshTime] = now };

			isActive = above or: {
				chDict[\lastAboveThreshTime].notNil and: { (now - chDict[\lastAboveThreshTime]) <= holdSec }
			};

			if (isActive) {
				if (wasActive.not or: { chDict[\phraseStartTime].isNil }) {
					chDict[\phraseStartTime] = now;
				};
				chDict[\silenceStartTime] = nil;
				ms[\phraseActive] = 1;
				ms[\phraseDurationSec] = (now - chDict[\phraseStartTime]).max(0.0);
				ms[\phraseDuration] = (ms[\phraseDurationSec] / 15.0).clip(0.0, 1.0);
				ms[\silenceDurationSec] = 0.0;
				ms[\silenceDuration] = 0.0;
			} {
				if (wasActive or: { chDict[\silenceStartTime].isNil }) {
					chDict[\silenceStartTime] = now;
				};
				chDict[\phraseStartTime] = nil;
				ms[\phraseActive] = 0;
				ms[\phraseDurationSec] = 0.0;
				ms[\phraseDuration] = 0.0;
				ms[\silenceDurationSec] = (now - chDict[\silenceStartTime]).max(0.0);
				ms[\silenceDuration] = (ms[\silenceDurationSec] / 15.0).clip(0.0, 1.0);
			};

			// Rolling duty cycle (~4 s at ~50 Hz = 160 samples max, time-stamped not needed)
			chDict[\dutyBuf].add(if (above) { 1.0 } { 0.0 });
			while { chDict[\dutyBuf].size > 160 } { chDict[\dutyBuf].removeAt(0) };
			ms[\dutyCycle] = (chDict[\dutyBuf].sum / chDict[\dutyBuf].size.max(1)).clip(0.0, 1.0);

			// Rhythmic regularity: 1 - speedVariance while active with >= 2 recent IOIs, decays to 0 on silence
			regTarget = if (isActive and: { chDict[\iois].size >= 2 } and: { sp[\timeSinceOnset] < (cfg[\densityWindowSec].max(1.5) * 1.5) }) {
				(1.0 - sp[\speedVariance]).clip(0.0, 1.0)
			} {
				0.0
			};

			// Composite musical arousal / energy (0..1):
			// 40% loudness + 25% onset speed + 20% spectral brightness + 15% timbral flux
			targetEnergy = (
				(loudNorm.asFloat.clip(0.0, 1.0) * 0.40) +
				(sp[\speed].asFloat.clip(0.0, 1.0) * 0.25) +
				(chDict[\lastCentNorm].asFloat.clip(0.0, 1.0) * 0.20) +
				(ms[\timbreFlux].asFloat.clip(0.0, 1.0) * 0.15)
			).clip(0.0, 1.0);
			if (isActive.not and: { loudNorm < 0.05 }) { targetEnergy = targetEnergy * 0.25 };

			if (chDict[\lastMusicalTick].isNil) {
				ms[\musicalEnergy] = targetEnergy;
				ms[\rhythmicRegularity] = regTarget;
			} {
				dt = (now - chDict[\lastMusicalTick]).clip(0.001, 1.0);
				slewSec = (cfg[\slewMs].max(20.0) * 0.001);
				alpha = 1.0 - exp(dt.neg / slewSec);
				ms[\musicalEnergy] = ms[\musicalEnergy] + ((targetEnergy - ms[\musicalEnergy]) * alpha);
				ms[\rhythmicRegularity] = ms[\rhythmicRegularity] + ((regTarget - ms[\rhythmicRegularity]) * alpha);
			};

			chDict[\lastMusicalTick] = now;
			ms
		};

		// Called on every \pitch frame: updates Melodic Contour, Pitch Range, Stability & Tonality
		~updateMusicalPitch = { |self, ch, pitchMidi, pitchConf, pitchHeld|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var ms = chDict[\musicalState];
			var lCtrl = chDict[\controllers][\loudness];
			var winSize = if (lCtrl.notNil) { lCtrl[\windowSize].asInteger.clip(5, 60) } { 15 };
			var conf = pitchConf.asFloat.clip(0.0, 1.0);
			var pBuf = chDict[\pitchBuf];

			chDict[\lastPitchConf] = conf;

			// Only push reliable, unheld MIDI notes into melodic gesture buffer
			if ((pitchHeld !== true) and: { conf >= 0.45 } and: { pitchMidi.asFloat > 12.0 } and: { pitchMidi.asFloat < 127.0 }) {
				var mean, std, minP, maxP, span, rawSlope;
				pBuf.add(pitchMidi.asFloat);
				while { pBuf.size > winSize } { pBuf.removeAt(0) };

				if (pBuf.size >= 3) {
					mean = pBuf.sum / pBuf.size;
					std = self.prStdDev(pBuf, mean);
					minP = pBuf.minItem;
					maxP = pBuf.maxItem;
					span = (maxP - minP).max(0.0);
					rawSlope = self.prLinearSlope(pBuf); // semitones per frame

					ms[\melodicContour] = (0.5 + (0.5 * tanh(rawSlope * 1.4))).clip(0.0, 1.0);
					ms[\pitchRangeSemitones] = span;
					ms[\pitchRange] = (span / 24.0).clip(0.0, 1.0);
					ms[\pitchStability] = (1.0 - (std / 3.0).clip(0.0, 1.0)).clip(0.0, 1.0);
				};
			} {
				// Gentle drift toward neutral contour (0.5) when unvoiced/silent
				ms[\melodicContour] = ms[\melodicContour] + ((0.5 - ms[\melodicContour]) * 0.08);
			};

			// Update combined tonality: 60% pitch clarity + 40% inverted spectral flatness
			ms[\tonality] = ((conf * 0.60) + ((1.0 - chDict[\lastFlatNorm].clip(0.0, 1.0)) * 0.40)).clip(0.0, 1.0);
			ms
		};

		// Called on every \spectral frame: updates Tonality & Timbre Flux
		~updateMusicalSpectral = { |self, ch, centNorm, flatnessNorm, noveltyNorm, centVar|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var ms = chDict[\musicalState];
			var fNorm = flatnessNorm.asFloat.clip(0.0, 1.0);
			var nNorm = noveltyNorm.asFloat.clip(0.0, 1.0);
			var cVar = centVar.asFloat.clip(0.0, 1.0);
			var rawFlux;

			chDict[\lastCentNorm] = centNorm.asFloat.clip(0.0, 1.0);
			chDict[\lastFlatNorm] = fNorm;
			chDict[\lastNovNorm] = nNorm;
			chDict[\lastCentVar] = cVar;

			ms[\tonality] = ((chDict[\lastPitchConf] * 0.60) + ((1.0 - fNorm) * 0.40)).clip(0.0, 1.0);

			rawFlux = ((cVar * 0.45) + (nNorm * 0.35) + (chDict[\mfccFlux] * 0.20)).clip(0.0, 1.0);
			ms[\timbreFlux] = ms[\timbreFlux] + ((rawFlux - ms[\timbreFlux]) * 0.25);
			ms
		};

		// Called on \mfcc frame (when MFCC is active): enriches timbreFlux with frame-to-frame L2 distance
		~updateMusicalMfcc = { |self, ch, mfccArr|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			if (mfccArr.notNil and: { mfccArr.size >= 4 }) {
				var prev = chDict[\lastMfcc];
				if (prev.notNil and: { prev.size == mfccArr.size }) {
					var sumSq = 0.0;
					mfccArr.size.do { |i|
						var d = mfccArr[i].asFloat - prev[i].asFloat;
						sumSq = sumSq + (d * d);
					};
					chDict[\mfccFlux] = (sumSq.sqrt / 12.0).clip(0.0, 1.0);
				};
				chDict[\lastMfcc] = mfccArr.collect(_.asFloat);
			};
		};

		// Multi-strip Ensemble Meta-Descriptors across all active channels
		~updateEnsemble = { |self, dspMgr|
			var es = self[\ensembleState];
			var activeCount = 0;
			var speakingCount = 0;
			var sumEnergy = 0.0;
			var sumSpeed = 0.0;
			self[\numChannels].do { |i|
				var chInfo = if (dspMgr.notNil) { dspMgr.getChannel(i + 1) } { nil };
				if (chInfo.notNil and: { chInfo[\active] === true }) {
					var chDict = self[\channels][i];
					var ms = chDict[\musicalState];
					var sp = chDict[\speedState];
					activeCount = activeCount + 1;
					if (ms[\phraseActive] > 0) { speakingCount = speakingCount + 1 };
					sumEnergy = sumEnergy + ms[\musicalEnergy];
					sumSpeed = sumSpeed + sp[\speed];
				};
			};
			if (activeCount <= 0) { activeCount = 1 };
			es[\ensembleActiveStrips] = activeCount;
			es[\ensembleVoicesCount] = speakingCount;
			es[\ensembleVoices] = (speakingCount / activeCount).clip(0.0, 1.0);
			es[\ensembleEnergy] = (sumEnergy / activeCount).clip(0.0, 1.0);
			es[\ensembleDensity] = (sumSpeed / activeCount).clip(0.0, 1.0);
			es
		};

		~getMusicalState = { |self, ch|
			self[\channels][self.prCheckCh(ch)][\musicalState]
		};

		~getEnsembleState = { |self|
			self[\ensembleState]
		};

		~getSpeedState = { |self, ch|
			self[\channels][self.prCheckCh(ch)][\speedState]
		};

		~getControllerState = { |self, ch, name|
			var c = self[\channels][self.prCheckCh(ch)][\controllers][name.asSymbol];
			if (c.notNil) { c[\state] } { nil }
		};

		~getAllControllers = { |self, ch|
			var ctrls = self[\channels][self.prCheckCh(ch)][\controllers];
			var out = IdentityDictionary.new;
			ctrls.keysValuesDo { |k, c| out[k] = c[\state] };
			out
		};

		~resetChannel = { |self, ch|
			var chDict = self[\channels][self.prCheckCh(ch)];
			chDict[\onsetTimes].clear;
			chDict[\iois].clear;
			chDict[\instRates].clear;
			chDict[\lastOnsetTime] = nil;
			chDict[\lastTickTime] = nil;
			chDict[\speedState][\onsetDensity] = 0.0;
			chDict[\speedState][\speed] = 0.0;
			chDict[\speedState][\tempoBpm] = 0.0;
			chDict[\speedState][\tempoNorm] = 0.0;
			chDict[\speedState][\speedSlope] = 0.5;
			chDict[\speedState][\speedVariance] = 0.0;
			chDict[\speedState][\speedDirection] = 0;
			chDict[\speedState][\timeSinceOnset] = 999.0;
			chDict[\lastMusicalTick] = nil;
			chDict[\lastAboveThreshTime] = nil;
			chDict[\phraseStartTime] = nil;
			chDict[\silenceStartTime] = nil;
			chDict[\dutyBuf].clear;
			chDict[\pitchBuf].clear;
			chDict[\lastMfcc] = nil;
			chDict[\mfccFlux] = 0.0;
			chDict[\musicalState][\phraseActive] = 0;
			chDict[\musicalState][\phraseDuration] = 0.0;
			chDict[\musicalState][\phraseDurationSec] = 0.0;
			chDict[\musicalState][\silenceDuration] = 0.0;
			chDict[\musicalState][\silenceDurationSec] = 0.0;
			chDict[\musicalState][\dutyCycle] = 0.0;
			chDict[\musicalState][\rhythmicRegularity] = 0.0;
			chDict[\musicalState][\melodicContour] = 0.5;
			chDict[\musicalState][\pitchRange] = 0.0;
			chDict[\musicalState][\pitchRangeSemitones] = 0.0;
			chDict[\musicalState][\pitchStability] = 1.0;
			chDict[\musicalState][\tonality] = 0.0;
			chDict[\musicalState][\timbreFlux] = 0.0;
			chDict[\musicalState][\musicalEnergy] = 0.0;
			chDict[\controllers].keysValuesDo { |k, c|
				c[\buf].clear;
				c[\state][\normalized] = 0.0;
				c[\state][\mean] = 0.0;
				c[\state][\slope] = 0.5;
				c[\state][\variance] = 0.0;
				c[\state][\direction] = 0;
			};
		};
	};

	meta.know = true;
	meta
};

// -----------------------------------------------------------------------------
// Unified Layer 1 -> Layer 2 Pipeline Connector
// Connects dsp_manager -> conditioner -> meta_engine and exposes clean callbacks
// for Stage 3 (Cuelist / Sequencer / OSC Router) and Stage 4 (UI telemetry).
// -----------------------------------------------------------------------------
~adAttachAnalysisPipeline = { |dspMgr, conditioner, metaEngine, mlEngine = nil|
	var pipe = Environment.make;
	var numCh = dspMgr[\numChannels];

	pipe.use {
		~dsp = dspMgr;
		~cond = conditioner;
		~meta = metaEngine;
		~ml = mlEngine;
		~numChannels = numCh;
		~latest = Array.fill(numCh, { |i|
			IdentityDictionary[
				\chId -> (i + 1),
				\loud -> nil,
				\pitch -> nil,
				\spectral -> nil,
				\mfcc -> nil,
				\mel -> nil,
				\speed -> nil,
				\musical -> nil,
				\ensemble -> nil,
				\ml -> nil,
				\controllers -> nil,
				\lastOnset -> nil,
				\lastSnapshot -> IdentityDictionary.new
			]
		});
		~listeners = IdentityDictionary[
			\frame -> nil,     // |ch, streamSym, data, chState|
			\onset -> nil,     // |ch, onsetEvent, speedState|
			\snapshot -> nil   // |ch, snapSym, data|
		];

		~on = { |self, key, func|
			self[\listeners][key.asSymbol] = func;
		};

		~getChannelState = { |self, ch|
			self[\latest][ch.asInteger - 1]
		};
	};

	// Wire DSP Manager callbacks -> Conditioner -> MetaEngine
	dspMgr.on(\loud, { |ch, rawLoud|
		var now = Main.elapsedTime;
		var cLoud = conditioner.processLoud(ch, rawLoud, now);
		var speedSt = metaEngine.updateSpeedTick(ch, now);
		var loudCtrl = metaEngine.pushController(ch, \loudness, cLoud[\loudnessDb][\value]);
		var musSt = metaEngine.updateMusicalLoud(ch, cLoud[\loudnessDb][\raw], cLoud[\loudnessDb][\value], now);
		var ensSt = metaEngine.updateEnsemble(dspMgr);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\loud] = cLoud;
		st[\speed] = speedSt;
		st[\musical] = musSt;
		st[\ensemble] = ensSt;
		st[\controllers] = metaEngine.getAllControllers(ch);
		if (cb.notNil) { cb.value(ch, \loud, cLoud, st) };
	});

	dspMgr.on(\onset, { |ch, rawOnset|
		var now = Main.elapsedTime;
		var speedSt = metaEngine.pushOnset(ch, now);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\onset];
		var evt = IdentityDictionary[
			\time -> now,
			\onsetMode -> rawOnset[\onsetMode],
			\loudnessDb -> rawOnset[\loudnessDb],
			\truePeakDb -> rawOnset[\truePeakDb],
			\grainerEnv -> rawOnset[\grainerEnv],
			\gateOpen -> rawOnset[\gateOpen],
			\speed -> speedSt.copy
		];
		st[\lastOnset] = evt;
		st[\speed] = speedSt;
		if (cb.notNil) { cb.value(ch, evt, speedSt) };
	});

	dspMgr.on(\pitch, { |ch, rawPitch|
		var now = Main.elapsedTime;
		var cPitch = conditioner.processPitch(ch, rawPitch, now);
		var musSt = metaEngine.updateMusicalPitch(ch, cPitch[\pitchMidi][\filtered], cPitch[\pitchConf][\raw], cPitch[\pitchHeld]);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\pitch] = cPitch;
		st[\musical] = musSt;
		if (cb.notNil) { cb.value(ch, \pitch, cPitch, st) };
	});

	dspMgr.on(\spectral, { |ch, rawSpec|
		var now = Main.elapsedTime;
		var cSpec = conditioner.processSpectral(ch, rawSpec, now);
		var centCtrl = metaEngine.pushController(ch, \centroid, cSpec[\centroid][\value]);
		var musSt = metaEngine.updateMusicalSpectral(
			ch,
			cSpec[\centroid][\value],
			cSpec[\flatness][\value],
			cSpec[\novelty][\value],
			centCtrl[\variance]
		);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\spectral] = cSpec;
		st[\musical] = musSt;
		st[\controllers] = metaEngine.getAllControllers(ch);
		if (cb.notNil) { cb.value(ch, \spectral, cSpec, st) };
	});

	dspMgr.on(\mfcc, { |ch, arr|
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		metaEngine.updateMusicalMfcc(ch, arr);
		st[\mfcc] = arr;
		if (mlEngine.notNil) {
			var chInfo = dspMgr.getChannel(ch);
			var mlCh = mlEngine[\channels][ch - 1];
			var mlOn = (chInfo.notNil and: { chInfo[\analyses][\ml] === true }) or: { mlCh[\recordingClassIdx].notNil };
			if (mlOn) {
				var loudDb = if (st[\loud].notNil) { st[\loud][\loudnessDb][\raw] } { -120.0 };
				st[\ml] = mlEngine.processFrame(ch, arr, st[\spectral], loudDb);
			};
		};
		if (cb.notNil) { cb.value(ch, \mfcc, arr, st) };
	});

	dspMgr.on(\mel, { |ch, arr|
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\mel] = arr;
		if (cb.notNil) { cb.value(ch, \mel, arr, st) };
	});

	dspMgr.on(\snapshotPitch, { |ch, rawSnap|
		var cSnap = conditioner.conditionSnapshotDict(ch, rawSnap);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\snapshot];
		st[\lastSnapshot][\pitch] = cSnap;
		if (cb.notNil) { cb.value(ch, \pitch, cSnap) };
	});

	dspMgr.on(\snapshotSpectral, { |ch, rawSnap|
		var cSnap = conditioner.conditionSnapshotDict(ch, rawSnap);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\snapshot];
		st[\lastSnapshot][\spectral] = cSnap;
		if (cb.notNil) { cb.value(ch, \spectral, cSnap) };
	});

	dspMgr.on(\snapshotMfcc, { |ch, arr|
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\snapshot];
		st[\lastSnapshot][\mfcc] = arr;
		if (cb.notNil) { cb.value(ch, \mfcc, arr) };
	});

	dspMgr.on(\snapshotMel, { |ch, arr|
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\snapshot];
		st[\lastSnapshot][\mel] = arr;
		if (cb.notNil) { cb.value(ch, \mel, arr) };
	});

	pipe.know = true;
	pipe
};
)
