// analysis-and-descriptors — Real-Time Timbre & Playing-Technique Classifier (Small-Data ML)
// Stage 2 (sclang): zero external dependencies (runs directly on FluCoMa 13 MFCC + 4 SpectralShape features).
//
// Features:
//   - 17-D perceptive vector: 13 MFCC + [centroid, spread, flatness, crest]
//   - Z-score standardization fitted on training frames
//   - Adaptive RBF-weighted k-NN classifier -> smooth continuous class probabilities (0..1) + winning class + confidence
//   - Silence-gated recording & inference (ignores room noise below minLoudDb)
//   - Compact JSON export/import persisted directly inside Cuelist files (no sidecar files)

(
~adCreateMlClassifier = { |numChannels = 16|
	var ml = Environment.make;

	ml.use {
		~numChannels = numChannels;
		~featDim = 17;
		~maxRawSamples = 240;
		~maxTrainPerClass = 50;

		~prMakeDefaultChannel = { |chId|
			IdentityDictionary[
				\chId -> chId,
				\kNeighbors -> 5,
				\smoothFrames -> 5,
				\minLoudDb -> -55.0,
				\minConf -> 0.55,
				\recordingClassIdx -> nil,
				\trained -> false,
				\classes -> List[
					IdentityDictionary[\name -> "Classe 1", \samples -> List.new],
					IdentityDictionary[\name -> "Classe 2", \samples -> List.new]
				],
				// Fitted model parameters
				\mean -> Array.fill(17, 0.0),
				\std -> Array.fill(17, 1.0),
				\exemplars -> List.new, // List of [classIdx, normFloatArray]
				// Live inference state
				\state -> IdentityDictionary[
					\trained -> false,
					\classIdx -> -1,
					\classNorm -> 0.0,
					\className -> "",
					\conf -> 0.0,
					\probs -> [0.0, 0.0],
					\prob0 -> 0.0,
					\prob1 -> 0.0,
					\prob2 -> 0.0,
					\prob3 -> 0.0,
					\prob4 -> 0.0,
					\prob5 -> 0.0
				]
			]
		};

		~channels = Array.fill(numChannels, { |i| ~prMakeDefaultChannel.value(i + 1) });

		~prCheckCh = { |self, ch|
			var idx = ch.asInteger - 1;
			if ((idx < 0) or: { idx >= self[\numChannels] }) {
				Error(("ML Classifier channel out of range (1.." ++ self[\numChannels] ++ "): " ++ ch)).throw;
			};
			idx
		};

		// Build 17-D feature vector from FluCoMa 13 MFCC + 4 SpectralShape descriptors
		~prBuildFeatureVec = { |self, mfccArr, specDict|
			var vec = Array.fill(17, 0.0);
			if (mfccArr.notNil) {
				13.min(mfccArr.size).do { |i|
					var v = mfccArr[i].asFloat;
					vec[i] = if (v.isNaN or: { v == inf } or: { v == -inf }) { 0.0 } { v };
				};
			};
			if (specDict.notNil) {
				[\centroid, \spread, \flatness, \crest].do { |sym, j|
					var entry = specDict[sym];
					var v = if (entry.isKindOf(Dictionary)) { (entry[\raw] ?? { 0.0 }).asFloat } { (entry ?? { 0.0 }).asFloat };
					vec[13 + j] = if (v.isNaN or: { v == inf } or: { v == -inf }) { 0.0 } { v };
				};
			};
			vec
		};

		~prSyncProbsScalars = { |self, st, probsArr|
			st[\probs] = probsArr;
			6.do { |k|
				st[("prob" ++ k).asSymbol] = if (k < probsArr.size) { probsArr[k].asFloat } { 0.0 };
			};
		};

		// --- Class & Config Management ---

		~setConfig = { |self, ch, patch|
			var c = self[\channels][self.prCheckCh(ch)];
			if (patch.isKindOf(Dictionary)) {
				if (patch[\kNeighbors].notNil or: { patch["kNeighbors"].notNil }) {
					c[\kNeighbors] = (patch[\kNeighbors] ?? { patch["kNeighbors"] }).asInteger.clip(1, 15);
				};
				if (patch[\smoothFrames].notNil or: { patch["smoothFrames"].notNil }) {
					c[\smoothFrames] = (patch[\smoothFrames] ?? { patch["smoothFrames"] }).asInteger.clip(1, 25);
				};
				if (patch[\minLoudDb].notNil or: { patch["minLoudDb"].notNil }) {
					c[\minLoudDb] = (patch[\minLoudDb] ?? { patch["minLoudDb"] }).asFloat.clip(-90.0, -5.0);
				};
				if (patch[\minConf].notNil or: { patch["minConf"].notNil }) {
					c[\minConf] = (patch[\minConf] ?? { patch["minConf"] }).asFloat.clip(0.0, 0.95);
				};
			};
			c
		};

		// Seed starter class names ONLY when the channel has no trained model and 0 recorded samples
		// (used by musical strip presets so existing user ML datasets are never overwritten).
		~seedStarterClasses = { |self, ch, classNames|
			var c = self[\channels][self.prCheckCh(ch)];
			var hasSamples = c[\classes].any { |cl| cl[\samples].size > 0 };
			if ((c[\trained].not) and: { hasSamples.not } and: { classNames.isKindOf(SequenceableCollection) } and: { classNames.size >= 2 }) {
				var capped = classNames.copyRange(0, (classNames.size - 1).min(5));
				c[\classes] = List.new;
				capped.do { |nm|
					c[\classes].add(IdentityDictionary[\name -> nm.asString, \samples -> List.new]);
				};
				self.prSyncProbsScalars(c[\state], Array.fill(c[\classes].size, 0.0));
				true
			} {
				false
			}
		};

		~addClass = { |self, ch, name = nil|
			var c = self[\channels][self.prCheckCh(ch)];
			if (c[\classes].size < 6) {
				var label = (name ?? { "Classe " ++ (c[\classes].size + 1) }).asString;
				c[\classes].add(IdentityDictionary[\name -> label, \samples -> List.new]);
				self.prSyncProbsScalars(c[\state], Array.fill(c[\classes].size, 0.0));
				true
			} {
				false
			}
		};

		~renameClass = { |self, ch, classIdx, newName|
			var c = self[\channels][self.prCheckCh(ch)];
			var ci = classIdx.asInteger;
			if ((ci >= 0) and: { ci < c[\classes].size }) {
				c[\classes][ci][\name] = newName.asString;
				if (c[\state][\classIdx] == ci) { c[\state][\className] = newName.asString };
				true
			} {
				false
			}
		};

		~clearClassSamples = { |self, ch, classIdx|
			var c = self[\channels][self.prCheckCh(ch)];
			var ci = classIdx.asInteger;
			if ((ci >= 0) and: { ci < c[\classes].size }) {
				c[\classes][ci][\samples].clear;
				if (c[\recordingClassIdx] == ci) { c[\recordingClassIdx] = nil };
				c[\trained] = false;
				c[\state][\trained] = false;
				true
			} {
				false
			}
		};

		~removeClass = { |self, ch, classIdx|
			var c = self[\channels][self.prCheckCh(ch)];
			var ci = classIdx.asInteger;
			if ((c[\classes].size > 2) and: { ci >= 0 } and: { ci < c[\classes].size }) {
				c[\classes].removeAt(ci);
				c[\recordingClassIdx] = nil;
				c[\trained] = false;
				c[\exemplars].clear;
				c[\state][\trained] = false;
				c[\state][\classIdx] = -1;
				c[\state][\className] = "";
				c[\state][\conf] = 0.0;
				self.prSyncProbsScalars(c[\state], Array.fill(c[\classes].size, 0.0));
				true
			} {
				false
			}
		};

		~setRecording = { |self, ch, classIdxOrNil|
			var c = self[\channels][self.prCheckCh(ch)];
			if (classIdxOrNil.isNil or: { classIdxOrNil.asInteger < 0 }) {
				c[\recordingClassIdx] = nil;
			} {
				var ci = classIdxOrNil.asInteger;
				if ((ci >= 0) and: { ci < c[\classes].size }) {
					c[\recordingClassIdx] = ci;
				} {
					c[\recordingClassIdx] = nil;
				};
			};
			c[\recordingClassIdx]
		};

		~resetChannel = { |self, ch|
			var idx = self.prCheckCh(ch);
			self[\channels][idx] = self[\prMakeDefaultChannel].value(idx + 1);
			self[\channels][idx]
		};

		// Uniformly subsample a List to at most `maxN` points to preserve temporal coverage
		~prSubsample = { |self, list, maxN|
			var n = list.size;
			if (n <= maxN) {
				list.asArray
			} {
				var step = n.asFloat / maxN.asFloat;
				Array.fill(maxN, { |k| list[(k * step).asInteger.clip(0, n - 1)] })
			}
		};

		// Fit Z-score standardizer and store standardized exemplars (fast: < 5 ms in sclang)
		~train = { |self, ch|
			var c = self[\channels][self.prCheckCh(ch)];
			var dim = self[\featDim];
			var maxPer = self[\maxTrainPerClass];
			var pooled = List.new;
			var activeClasses = 0;
			var mean, std, nTotal;

			c[\recordingClassIdx] = nil;

			c[\classes].do { |cls, ci|
				if (cls[\samples].size >= 3) {
					var sub = self.prSubsample(cls[\samples], maxPer);
					activeClasses = activeClasses + 1;
					sub.do { |vec| pooled.add([ci, vec]) };
				};
			};

			if (activeClasses < 2) {
				c[\trained] = false;
				c[\state][\trained] = false;
				IdentityDictionary[\ok -> false, \reason -> "Need at least 2 classes with >= 3 samples each"]
			} {
				nTotal = pooled.size;
				mean = Array.fill(dim, 0.0);
				std = Array.fill(dim, 0.0);

				pooled.do { |pair|
					var v = pair[1];
					dim.do { |d| mean[d] = mean[d] + v[d] };
				};
				dim.do { |d| mean[d] = mean[d] / nTotal };

				pooled.do { |pair|
					var v = pair[1];
					dim.do { |d|
						var diff = v[d] - mean[d];
						std[d] = std[d] + (diff * diff);
					};
				};
				dim.do { |d| std[d] = (std[d] / nTotal).sqrt.max(1e-4) };

				c[\mean] = mean;
				c[\std] = std;
				c[\exemplars].clear;
				pooled.do { |pair|
					var ci = pair[0];
					var v = pair[1];
					var nv = Array.fill(dim, { |d| (v[d] - mean[d]) / std[d] });
					c[\exemplars].add([ci, nv]);
				};

				c[\trained] = true;
				c[\state][\trained] = true;
				c[\state][\classIdx] = -1;
				c[\state][\className] = "";
				c[\state][\conf] = 0.0;
				self.prSyncProbsScalars(c[\state], Array.fill(c[\classes].size, 0.0));

				IdentityDictionary[\ok -> true, \numClasses -> activeClasses, \totalSamples -> nTotal]
			}
		};

		// Real-time frame processor (called from pipeline \mfcc stream when ML is enabled or recording)
		~processFrame = { |self, ch, mfccArr, specDict, loudDb|
			var c = self[\channels][self.prCheckCh(ch)];
			var st = c[\state];
			var dim = self[\featDim];
			var loud = (loudDb ?? { -120.0 }).asFloat;
			var isAudible = loud >= c[\minLoudDb];

			if (isAudible and: { mfccArr.notNil } and: { mfccArr.size >= 4 }) {
				var vec = self.prBuildFeatureVec(mfccArr, specDict);

				// 1. Recording mode: collect clean audible frames into active class
				if (c[\recordingClassIdx].notNil) {
					var ci = c[\recordingClassIdx];
					if (ci < c[\classes].size) {
						var sList = c[\classes][ci][\samples];
						sList.add(vec);
						while { sList.size > self[\maxRawSamples] } { sList.removeAt(0) };
					};
				};

				// 2. Real-time inference (adaptive RBF-weighted k-NN + temporal smoothing)
				if (c[\trained] and: { c[\exemplars].notEmpty }) {
					var mean = c[\mean];
					var std = c[\std];
					var nv = Array.fill(dim, { |d| (vec[d] - mean[d]) / std[d] });
					var numCls = c[\classes].size;
					var exList = c[\exemplars];
					var k = c[\kNeighbors].clip(1, exList.size);
					var dists = Array.new(exList.size);
					var topK, sigma2, weights, sumW, rawProbs, prevProbs, smoothProbs, alpha;
					var bestIdx = 0, bestProb = -1.0;

					exList.do { |pair|
						var ev = pair[1];
						var d2 = 0.0;
						dim.do { |d|
							var diff = nv[d] - ev[d];
							d2 = d2 + (diff * diff);
						};
						dists.add([d2, pair[0]]);
					};
					dists.sort { |a, b| a[0] < b[0] };
					topK = dists.copyRange(0, k - 1);

					// Adaptive bandwidth from median of k nearest distances (robust across instruments)
					sigma2 = (topK[(k / 2).asInteger][0]).max(0.5);
					weights = Array.fill(numCls, 0.0);
					sumW = 0.0;
					topK.do { |item|
						var w = exp(item[0].neg / (2.0 * sigma2));
						var ci = item[1];
						if (ci < numCls) {
							weights[ci] = weights[ci] + w;
							sumW = sumW + w;
						};
					};

					rawProbs = if (sumW > 1e-12) {
						weights.collect { |w| w / sumW }
					} {
						Array.fill(numCls, 1.0 / numCls.max(1))
					};

					alpha = 2.0 / (c[\smoothFrames].max(1) + 1.0);
					prevProbs = st[\probs];
					if (prevProbs.isNil or: { prevProbs.size != numCls }) {
						smoothProbs = rawProbs;
					} {
						smoothProbs = Array.fill(numCls, { |ci|
							prevProbs[ci] + ((rawProbs[ci] - prevProbs[ci]) * alpha)
						});
					};

					smoothProbs.do { |p, ci|
						if (p > bestProb) {
							bestProb = p;
							bestIdx = ci;
						};
					};

					st[\trained] = true;
					// Sticky confidence hysteresis: only switch winning class when confidence >= minConf (or first prediction)
					if ((st[\classIdx] < 0) or: { bestProb >= (c[\minConf] ?? { 0.55 }) }) {
						st[\classIdx] = bestIdx;
						st[\classNorm] = if (numCls > 1) { bestIdx.asFloat / (numCls - 1).asFloat } { 0.0 };
						st[\className] = c[\classes][bestIdx][\name];
					};
					st[\conf] = bestProb.clip(0.0, 1.0);
					self.prSyncProbsScalars(st, smoothProbs);
				};
			};

			st
		};

		~getState = { |self, ch|
			self[\channels][self.prCheckCh(ch)][\state]
		};

		// UI-friendly metadata snapshot for channel `ch` (no heavy sample arrays sent over UDP)
		~getUiSummary = { |self, ch|
			var c = self[\channels][self.prCheckCh(ch)];
			Dictionary[
				"ch" -> c[\chId],
				"trained" -> c[\trained],
				"recordingClassIdx" -> (c[\recordingClassIdx] ?? { -1 }),
				"kNeighbors" -> c[\kNeighbors],
				"smoothFrames" -> c[\smoothFrames],
				"minLoudDb" -> c[\minLoudDb],
				"minConf" -> (c[\minConf] ?? { 0.55 }),
				"classes" -> c[\classes].collect { |cls, i|
					Dictionary[
						"idx" -> i,
						"name" -> cls[\name],
						"count" -> cls[\samples].size
					]
				}.asArray
			]
		};

		// Compact JSON persistence (saved inside Cuelist channels[ch]["mlModel"])
		~exportModel = { |self, ch|
			var c = self[\channels][self.prCheckCh(ch)];
			var hasAny = c[\classes].any { |cls| cls[\samples].notEmpty };
			if (hasAny.not and: { c[\trained].not }) {
				nil
			} {
				Dictionary[
					"trained" -> c[\trained],
					"kNeighbors" -> c[\kNeighbors],
					"smoothFrames" -> c[\smoothFrames],
					"minLoudDb" -> c[\minLoudDb],
					"minConf" -> (c[\minConf] ?? { 0.55 }),
					"classes" -> c[\classes].collect { |cls|
						var sub = self.prSubsample(cls[\samples], 40);
						Dictionary[
							"name" -> cls[\name],
							"samples" -> sub.collect { |v| v.collect { |x| x.asFloat.round(0.001) } }
						]
					}.asArray
				]
			}
		};

		~importModel = { |self, ch, dict|
			if (dict.isKindOf(Dictionary)) {
				var idx = self.prCheckCh(ch);
				var c = self[\channels][idx];
				self.setConfig(ch, dict);
				if (dict["classes"].isKindOf(SequenceableCollection) and: { dict["classes"].size >= 2 }) {
					c[\classes].clear;
					dict["classes"].do { |clsDict, i|
						var sList = List.new;
						if (clsDict["samples"].isKindOf(SequenceableCollection)) {
							clsDict["samples"].do { |row|
								if (row.isKindOf(SequenceableCollection) and: { row.size >= 4 }) {
									var vec = Array.fill(17, { |d| if (d < row.size) { row[d].asFloat } { 0.0 } });
									sList.add(vec);
								};
							};
						};
						c[\classes].add(IdentityDictionary[
							\name -> (clsDict["name"] ?? { "Classe " ++ (i + 1) }).asString,
							\samples -> sList
						]);
					};
					self.prSyncProbsScalars(c[\state], Array.fill(c[\classes].size, 0.0));
				};
				if (dict["trained"] === true) {
					self.train(ch);
				};
			};
		};
	};

	ml.know = true;
	ml
};
)
