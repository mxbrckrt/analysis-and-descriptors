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
				// Speed / onset density tracker config & runtime
				\speedCfg -> IdentityDictionary[
					\history -> 7,             // IOI window size (Data Knot default: 7)
					\densityWindowSec -> 2.0,  // sliding window for onset density (evts/s)
					\maxDensityHz -> 12.0,     // density corresponding to speed = 1.0
					\slewMs -> 500.0,          // smoothing time constant (ms)
					\tempoMinBpm -> 30.0,
					\tempoMaxBpm -> 240.0,
					\slopeDeadband -> 0.02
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
				// Rolling controller trackers (default: loudness & centroid)
				\controllers -> IdentityDictionary[
					\loudness -> mkController.value(15),
					\centroid -> mkController.value(15)
				]
			]
		});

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
~adAttachAnalysisPipeline = { |dspMgr, conditioner, metaEngine|
	var pipe = Environment.make;
	var numCh = dspMgr[\numChannels];

	pipe.use {
		~dsp = dspMgr;
		~cond = conditioner;
		~meta = metaEngine;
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
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\loud] = cLoud;
		st[\speed] = speedSt;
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
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\pitch] = cPitch;
		if (cb.notNil) { cb.value(ch, \pitch, cPitch, st) };
	});

	dspMgr.on(\spectral, { |ch, rawSpec|
		var now = Main.elapsedTime;
		var cSpec = conditioner.processSpectral(ch, rawSpec, now);
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		metaEngine.pushController(ch, \centroid, cSpec[\centroid][\value]);
		st[\spectral] = cSpec;
		st[\controllers] = metaEngine.getAllControllers(ch);
		if (cb.notNil) { cb.value(ch, \spectral, cSpec, st) };
	});

	dspMgr.on(\mfcc, { |ch, arr|
		var st = pipe[\latest][ch - 1];
		var cb = pipe[\listeners][\frame];
		st[\mfcc] = arr;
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
