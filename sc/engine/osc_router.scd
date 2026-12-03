// analysis-and-descriptors — Multi-Destination OSC Router with Anti-Saturation
// Stage 3 (sclang): routes conditioned descriptors, meta-descriptors, onset triggers,
// onset snapshots, and Cue one-shot messages to named UDP OSC destinations.
//
// Invariants enforced:
//   - Instant OSC Gate per route (zero wake latency; DSP remains hot).
//   - Per-destination rate-limiting (e.g. 30-60 Hz for video/lights) on continuous RT streams.
//   - Deadband ("send on change") on continuous RT scalars to avoid OSC saturation.
//   - Onset triggers, Onset Snapshots, and Cue one-shot messages ALWAYS bypass continuous
//     rate-limiting and deadband for minimum latency.

(
~adCreateOscRouter = {
	var router = Environment.make;

	router.use {
		~targets = Dictionary.new; // targetId (String) -> Dictionary
		~routes = Dictionary.new;  // routeId (String) -> Dictionary
		~globalMute = false;       // master stage kill-switch (blocks all outgoing UDP without mutating Gates)
		~monitorCallback = nil;    // |targetId, address, args, kind|
		~stats = IdentityDictionary[
			\sentContinuous -> 0,
			\sentPriority -> 0,
			\droppedRate -> 0,
			\droppedDeadband -> 0,
			\droppedGate -> 0
		];

		// --- Targets Management ---

		~setTarget = { |self, id, host = "127.0.0.1", port = 9000, maxRateHz = 60.0, defaultDeadband = 0.002, enabled = true, appPreset = "custom"|
			var tid = id.asString;
			var addr = NetAddr(host.asString, port.asInteger);
			self[\targets][tid] = IdentityDictionary[
				\id -> tid,
				\baseHost -> host.asString,
				\basePort -> port.asInteger,
				\host -> host.asString,
				\port -> port.asInteger,
				\netAddr -> addr,
				\maxRateHz -> maxRateHz.asFloat.max(0.5),
				\defaultDeadband -> defaultDeadband.asFloat.max(0.0),
				\enabled -> enabled.asBoolean,
				\appPreset -> (appPreset ?? { "custom" }).asString,
				\sentTimestamps -> List.new
			];
			self[\targets][tid]
		};

		// Record an outgoing UDP packet timestamp on target `t` for live msg/s metering
		~prRecordSend = { |self, t, now|
			var ts = t[\sentTimestamps];
			if (ts.notNil) {
				ts.add(now);
				while { ts.size > 500 } { ts.removeAt(0) };
			};
		};

		// Compute live UDP throughput (msg/s over last 1.0 s) per target and total
		~getThroughput = { |self, now|
			var cutoff, perTarget = Dictionary.new, total = 0;
			now = now ?? { Main.elapsedTime };
			cutoff = now - 1.0;
			self[\targets].keysValuesDo { |tid, t|
				var ts = t[\sentTimestamps];
				var cnt = 0;
				if (ts.notNil) {
					while { ts.notEmpty and: { ts[0] < cutoff } } { ts.removeAt(0) };
					cnt = ts.size;
				};
				perTarget[tid] = cnt;
				total = total + cnt;
			};
			IdentityDictionary[\total -> total, \perTarget -> perTarget]
		};

		// Machine-local network override (never modifies baseHost/basePort saved in Cuelists)
		~applyMachineOverride = { |self, id, host = nil, port = nil|
			var t = self[\targets][id.asString];
			if (t.notNil) {
				var newHost = if (host.notNil and: { host.asString.notEmpty }) { host.asString } { t[\baseHost] };
				var newPort = if (port.notNil and: { port.asInteger > 0 }) { port.asInteger } { t[\basePort] };
				t[\host] = newHost;
				t[\port] = newPort;
				t[\netAddr] = NetAddr(newHost, newPort);
			};
		};

		~removeTarget = { |self, id|
			self[\targets].removeAt(id.asString);
		};

		~setTargetEnabled = { |self, id, bool|
			var t = self[\targets][id.asString];
			if (t.notNil) { t[\enabled] = bool.asBoolean };
		};

		~setTargetRate = { |self, id, maxRateHz|
			var t = self[\targets][id.asString];
			if (t.notNil) { t[\maxRateHz] = maxRateHz.asFloat.max(0.5) };
		};

		~getTarget = { |self, id|
			self[\targets][id.asString]
		};

		// --- Routes Management ---

		~setRoute = { |self, routeDict|
			var get = { |k, def|
				var v = routeDict[k.asString] ?? { routeDict[k.asSymbol] };
				if (v.isNil) { def } { v }
			};
			var rid = get.value(\id, "route_" ++ self[\routes].size).asString;
			var existing = self[\routes][rid];
			var srcStr = get.value(\source, "loudnessDb").asString;
			var rawMode = get.value(\mode, if (srcStr == "onset") { "onset" } { "rt" }).asSymbol;
			var normMode = if (srcStr == "onset") { \onset } { rawMode };
			var r = IdentityDictionary[
				\id -> rid,
				\ch -> get.value(\ch, 1).asInteger,
				\source -> srcStr,
				\mode -> normMode, // \rt, \snapshot, \onset
				\target -> get.value(\target, "default").asString,
				\address -> get.value(\address, "/ad/ch1/val").asString,
				\gate -> get.value(\gate, true).asBoolean,
				\raw -> get.value(\raw, false).asBoolean,
				\outMin -> get.value(\outMin, 0.0).asFloat,
				\outMax -> get.value(\outMax, 1.0).asFloat,
				\onsetBehavior -> get.value(\onsetBehavior, "bang").asSymbol, // \bang, \pulse, \toggle
				\pulseMs -> get.value(\pulseMs, 50.0).asFloat.clip(10.0, 2000.0),
				\toggleState -> if (existing.notNil) { existing[\toggleState] ?? { false } } { false },
				\deadband -> get.value(\deadband, nil),
				\maxRateHz -> get.value(\maxRateHz, nil),
				\lastSentTime -> if (existing.notNil) { existing[\lastSentTime] } { -999.0 },
				\lastSentVal -> if (existing.notNil) { existing[\lastSentVal] } { nil }
			];
			self[\routes][rid] = r;
			r
		};

		~removeRoute = { |self, id|
			self[\routes].removeAt(id.asString);
		};

		~clearRoutes = { |self|
			self[\routes].clear;
		};

		// Instant OSC Gate toggle (0 ms wake latency; optionally resets lastSentVal so next value sends immediately)
		~setGate = { |self, routeId, isOpen|
			var r = self[\routes][routeId.asString];
			if (r.notNil) {
				var wasClosed = r[\gate].not;
				r[\gate] = isOpen.asBoolean;
				if (wasClosed and: { r[\gate] }) {
					// Force immediate refresh when re-opening gate
					r[\lastSentVal] = nil;
				};
			};
		};

		~setRouteRange = { |self, routeId, outMin, outMax|
			var r = self[\routes][routeId.asString];
			if (r.notNil) {
				if (outMin.notNil) { r[\outMin] = outMin.asFloat };
				if (outMax.notNil) { r[\outMax] = outMax.asFloat };
			};
		};

		~getRoute = { |self, routeId|
			self[\routes][routeId.asString]
		};

		~onMonitor = { |self, func|
			self[\monitorCallback] = func;
		};

		~setGlobalMute = { |self, bool|
			self[\globalMute] = bool.asBoolean;
		};

		~resetStats = { |self|
			self[\stats].keysDo { |k| self[\stats][k] = 0 };
		};

		// --- Priority Immediate Send (Cue one-shots, onsets, snapshots) ---

		~sendOneShot = { |self, targetId, address, args = nil, kind = \oneshot|
			if (self[\globalMute] === true) {
				false
			} {
				var t = self[\targets][targetId.asString];
				var argArr = if (args.isNil) {
					[]
				} {
					if (args.isKindOf(SequenceableCollection) and: { args.isKindOf(String).not }) {
						args.asArray
					} {
						[args]
					}
				};
				if (t.notNil and: { t[\enabled] }) {
					t[\netAddr].sendMsg(address.asString, *argArr);
					self.prRecordSend(t, Main.elapsedTime);
					self[\stats][\sentPriority] = self[\stats][\sentPriority] + 1;
					if (self[\monitorCallback].notNil) {
						self[\monitorCallback].value(t[\id], address.asString, argArr, kind);
					};
					true
				} {
					false
				}
			}
		};

		// Extract a metric value from a channel's AnalysisPipeline state (`chState`)
		~prResolveMetric = { |self, srcStr, chState, useRaw|
			var sym = srcStr.asSymbol;
			var val = nil;

			// 1. Check conditioned loudness / pitch / spectral scalars
			if (chState[\loud].notNil and: { chState[\loud][sym].notNil }) {
				var entry = chState[\loud][sym];
				val = if (entry.isKindOf(Dictionary)) {
					if (useRaw) { entry[\filtered] ?? { entry[\raw] } } { entry[\value] }
				} {
					entry // e.g. gateOpen scalar
				};
			};

			if (val.isNil and: { chState[\pitch].notNil } and: { chState[\pitch][sym].notNil }) {
				var entry = chState[\pitch][sym];
				val = if (entry.isKindOf(Dictionary)) {
					if (useRaw) { entry[\filtered] ?? { entry[\raw] } } { entry[\value] }
				} {
					if (entry === true) { 1 } { if (entry === false) { 0 } { entry } }
				};
			};

			if (val.isNil and: { chState[\spectral].notNil } and: { chState[\spectral][sym].notNil }) {
				var entry = chState[\spectral][sym];
				val = if (entry.isKindOf(Dictionary)) {
					if (useRaw) { entry[\filtered] ?? { entry[\raw] } } { entry[\value] }
				} {
					entry
				};
			};

			// 2. Check vectors (\mfcc, \mel)
			if (val.isNil and: { sym == \mfcc }) { val = chState[\mfcc] };
			if (val.isNil and: { sym == \mel }) { val = chState[\mel] };

			// 3. Check speed meta-descriptors
			if (val.isNil and: { chState[\speed].notNil } and: { chState[\speed][sym].notNil }) {
				val = chState[\speed][sym];
			};

			// 3b. Check high-level musical meta-descriptors (v2)
			if (val.isNil and: { chState[\musical].notNil } and: { chState[\musical][sym].notNil }) {
				val = if (useRaw) {
					switch (sym,
						\phraseDuration, { chState[\musical][\phraseDurationSec] },
						\silenceDuration, { chState[\musical][\silenceDurationSec] },
						\pitchRange, { chState[\musical][\pitchRangeSemitones] },
						{ chState[\musical][sym] }
					)
				} {
					chState[\musical][sym]
				};
			};

			// 3c. Check multi-strip Ensemble meta-descriptors (v2)
			if (val.isNil and: { chState[\ensemble].notNil } and: { chState[\ensemble][sym].notNil }) {
				val = if (useRaw and: { sym == \ensembleVoices }) {
					chState[\ensemble][\ensembleVoicesCount]
				} {
					chState[\ensemble][sym]
				};
			};

			// 3d. Check ML Timbre Classifier outputs (mlClass, mlConf, mlProbs, mlProb0..5)
			if (val.isNil and: { chState[\ml].notNil } and: { chState[\ml][\trained] === true }) {
				val = switch (sym,
					\mlClass, { if (useRaw) { chState[\ml][\classIdx] } { chState[\ml][\classNorm] } },
					\mlConf, { chState[\ml][\conf] },
					\mlProbs, { chState[\ml][\probs] },
					\mlProb0, { chState[\ml][\prob0] },
					\mlProb1, { chState[\ml][\prob1] },
					\mlProb2, { chState[\ml][\prob2] },
					\mlProb3, { chState[\ml][\prob3] },
					\mlProb4, { chState[\ml][\prob4] },
					\mlProb5, { chState[\ml][\prob5] },
					{ nil }
				);
			};

			// 4. Check rolling controllers ("loudness_mean", "centroid_slope", etc.)
			if (val.isNil and: { chState[\controllers].notNil }) {
				var parts = srcStr.split($_);
				if (parts.size == 2) {
					var ctrl = chState[\controllers][parts[0].asSymbol];
					if (ctrl.notNil) {
						val = ctrl[parts[1].asSymbol];
					};
				};
			};

			val
		};

		// Map a normalized scalar [0..1] to route [outMin..outMax] (raw mode skips rescaling)
		~prScaleScalar = { |self, r, val|
			if (r[\raw]) {
				val.asFloat
			} {
				r[\outMin] + (val.asFloat * (r[\outMax] - r[\outMin]))
			}
		};

		// Check whether a given route source belongs to the updated stream
		~prStreamMatchesSource = { |self, streamSym, srcStr|
			switch (streamSym,
				\loud, {
					["loudnessDb", "truePeakDb", "loudnessDeriv", "grainerEnv", "rmsDb", "peakDb", "gateOpen",
					 "onsetDensity", "speed", "tempoBpm", "tempoNorm", "speedSlope", "speedVariance", "speedDirection", "timeSinceOnset",
					 "phraseActive", "phraseDuration", "silenceDuration", "dutyCycle", "rhythmicRegularity", "musicalEnergy",
					 "ensembleVoices", "ensembleEnergy", "ensembleDensity",
					 "loudness_normalized", "loudness_mean", "loudness_slope", "loudness_variance", "loudness_direction"
					].includesEqual(srcStr)
				},
				\pitch, {
					["pitchMidi", "pitchHz", "pitchConf", "pitchHeld",
					 "melodicContour", "pitchRange", "pitchStability", "tonality"
					].includesEqual(srcStr)
				},
				\spectral, {
					["centroid", "spread", "skewness", "kurtosis", "rolloffLow", "rolloffMid", "rolloffHigh",
					 "flatness", "crest", "novelty", "centroidDeriv", "flatnessDeriv",
					 "tonality", "timbreFlux",
					 "centroid_normalized", "centroid_mean", "centroid_slope", "centroid_variance", "centroid_direction"
					].includesEqual(srcStr)
				},
				\mfcc, {
					["mfcc", "mlClass", "mlConf", "mlProbs", "mlProb0", "mlProb1", "mlProb2", "mlProb3", "mlProb4", "mlProb5"].includesEqual(srcStr)
				},
				\mel, { srcStr == "mel" },
				{ true }
			)
		};

		// --- Pipeline Event Handlers ---

		// Check whether the logical analysis module owning `srcStr` is enabled on the strip
		~prAnalysisActiveForSource = { |self, srcStr, analysesDict|
			if (analysesDict.isNil) {
				true
			} {
				var modKey = if (["loudnessDb", "truePeakDb", "loudnessDeriv", "rmsDb", "peakDb"].includesEqual(srcStr)) {
					\loudness
				} {
					if (["grainerEnv", "onset", "onset_detail"].includesEqual(srcStr)) {
						\onset
					} {
						if (["pitchMidi", "pitchHz", "pitchConf", "pitchHeld"].includesEqual(srcStr)) {
							\pitch
						} {
							if (["mfcc", "mel"].includesEqual(srcStr)) {
								\mfccMel
							} {
								if (["mlClass", "mlConf", "mlProbs", "mlProb0", "mlProb1", "mlProb2", "mlProb3", "mlProb4", "mlProb5"].includesEqual(srcStr)) {
									\ml
								} {
									if (["centroid", "spread", "skewness", "kurtosis", "rolloffLow", "rolloffMid", "rolloffHigh", "flatness", "crest", "novelty", "centroidDeriv", "flatnessDeriv"].includesEqual(srcStr)) {
										\spectral
									} {
										\meta
									}
								}
							}
						}
					}
				};
				analysesDict[modKey] !== false
			}
		};

		// Continuous RT frame handler (enforces OSC Gate + active analysis + rate-limit + deadband)
		~handleFrame = { |self, ch, streamSym, data, chState, now, analysesDict = nil|
			if (self[\globalMute] !== true) {
			now = now ?? { Main.elapsedTime };

			self[\routes].keysValuesDo { |rid, r|
				if ((r[\ch] == ch) and: { r[\mode] == \rt } and: { self.prStreamMatchesSource(streamSym, r[\source]) } and: { self.prAnalysisActiveForSource(r[\source], analysesDict) }) {
					if (r[\gate].not) {
						self[\stats][\droppedGate] = self[\stats][\droppedGate] + 1;
					} {
						var t = self[\targets][r[\target]];
						if (t.notNil and: { t[\enabled] }) {
							var maxRate = r[\maxRateHz] ?? { t[\maxRateHz] };
							var minDt = 1.0 / maxRate.max(0.5);
							if ((now - r[\lastSentTime]) < minDt) {
								self[\stats][\droppedRate] = self[\stats][\droppedRate] + 1;
							} {
								var val = self.prResolveMetric(r[\source], chState, r[\raw]);
								if (val.notNil) {
									if (val.isKindOf(SequenceableCollection)) {
										// Vector stream (MFCC / MelBands): rate-limited, no scalar deadband
										t[\netAddr].sendMsg(r[\address], *val);
										self.prRecordSend(t, now);
										r[\lastSentTime] = now;
										self[\stats][\sentContinuous] = self[\stats][\sentContinuous] + 1;
										if (self[\monitorCallback].notNil) {
											self[\monitorCallback].value(t[\id], r[\address], val, \rt);
										};
									} {
										var outVal = self.prScaleScalar(r, val);
										var db = (r[\deadband] ?? { t[\defaultDeadband] }).asFloat;
										var changed = r[\lastSentVal].isNil or: { (outVal - r[\lastSentVal]).abs >= db };
										if (changed) {
											t[\netAddr].sendMsg(r[\address], outVal);
											self.prRecordSend(t, now);
											r[\lastSentTime] = now;
											r[\lastSentVal] = outVal;
											self[\stats][\sentContinuous] = self[\stats][\sentContinuous] + 1;
											if (self[\monitorCallback].notNil) {
												self[\monitorCallback].value(t[\id], r[\address], [outVal], \rt);
											};
										} {
											self[\stats][\droppedDeadband] = self[\stats][\droppedDeadband] + 1;
										};
									};
								};
							};
						};
					};
				};
			};
			};
		};

		// Immediate onset trigger handler (bypasses continuous rate-limiter & deadband!)
		// Supports 3 behaviors per route:
		//   - \bang   : sends single [1] per attack (Max, QLab, sequencers)
		//   - \pulse  : synth-style gate — sends [1], then auto-returns [0] after pulseMs (Resolume/TD/DMX)
		//   - \toggle : alternates [1] / [0] on each attack
		~handleOnset = { |self, ch, onsetEvt, speedSt|
			self[\routes].keysValuesDo { |rid, r|
				if ((r[\ch] == ch) and: { (r[\mode] == \onset) or: { r[\source] == "onset" } }) {
					if (r[\gate].not) {
						self[\stats][\droppedGate] = self[\stats][\droppedGate] + 1;
					} {
						var beh = r[\onsetBehavior] ?? { \bang };
						if (beh == \toggle) {
							r[\toggleState] = (r[\toggleState] ?? { false }).not;
							self.sendOneShot(r[\target], r[\address], [if (r[\toggleState]) { 1 } { 0 }], \onset);
						} {
							var payload = if (r[\source] == "onset_detail") {
								[1, onsetEvt[\loudnessDb].asFloat, onsetEvt[\grainerEnv].asFloat]
							} {
								[1]
							};
							self.sendOneShot(r[\target], r[\address], payload, \onset);
							if (beh == \pulse) {
								var durSec = (r[\pulseMs] ?? { 50.0 }).asFloat.clip(10.0, 2000.0) * 0.001;
								var tgt = r[\target];
								var adr = r[\address];
								SystemClock.sched(durSec, {
									self.sendOneShot(tgt, adr, [0], \onset);
									nil
								});
							};
						};
					};
				};
			};
		};

		// Immediate onset-snapshot handler (bypasses continuous rate-limiter & deadband!)
		~handleSnapshot = { |self, ch, snapSym, snapData|
			self[\routes].keysValuesDo { |rid, r|
				if ((r[\ch] == ch) and: { r[\mode] == \snapshot }) {
					if (r[\gate].not) {
						self[\stats][\droppedGate] = self[\stats][\droppedGate] + 1;
					} {
						var matchedVal = nil;
						if ((snapSym == \mfcc) and: { r[\source] == "mfcc" }) {
							matchedVal = snapData;
						};
						if ((snapSym == \mel) and: { r[\source] == "mel" }) {
							matchedVal = snapData;
						};
						if (matchedVal.isNil and: { snapData.isKindOf(Dictionary) }) {
							var entry = snapData[r[\source].asSymbol];
							if (entry.notNil) {
								var scalar = if (r[\raw]) { entry[\raw] } { entry[\value] };
								matchedVal = [self.prScaleScalar(r, scalar)];
							};
						};
						if (matchedVal.notNil) {
							self.sendOneShot(r[\target], r[\address], matchedVal, \snapshot);
						};
					};
				};
			};
		};
	};

	router.know = true;
	router
};
)
