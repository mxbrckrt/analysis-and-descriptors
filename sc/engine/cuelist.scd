// analysis-and-descriptors — Cuelist, Sequencer & Trigger Engine (Stage 3: sclang)
//
// Manages versioned JSON Cuelists (`schemaVersion: 1`) and orchestrates:
//   - Cue recall (manual, external OSC, optional MIDI, timed auto-follow, audio-conditional)
//   - Strict separation between instant OSC Gates and optional granular DSP Bypass
//   - Smooth parameter interpolation over `fadeTime` seconds (DSP params, conditioning, route ranges)
//   - Immediate priority Cue one-shot OSC messages (bypasses continuous rate-limiter)
//   - Audio-conditional triggers with sustained hold duration (`holdSec`) and cooldown

(
~adCreateCuelistEngine = { |dspMgr, conditioner, metaEngine, oscRouter, mlEngine = nil|
	var eng = Environment.make;

	// Discrete DSP parameters that must jump immediately rather than interpolate
	var discreteDspParams = IdentitySet[
		\inBus, \useExtBus, \hpfBypass, \lpfBypass, \onsetMode, \onsetUseGate,
		\onsetMetric, \pitchAlgo, \noveltyAlgo, \mfccStartCoeff, \melScale,
		\rtEnabled, \snapshotEnabled
	];

	eng.use {
		~dsp = dspMgr;
		~cond = conditioner;
		~meta = metaEngine;
		~osc = oscRouter;
		~ml = mlEngine;

		~schemaVersion = 1;
		~projectName = "Untitled";
		~projectData = Dictionary.new;
		~cues = List.new;          // List of Cue Dictionaries (String keys)
		~currentCueIndex = nil;    // 0-based index into ~cues
		~currentCueId = nil;

		// Active routines & listeners
		~fadeRoutine = nil;
		~autoFollowRoutine = nil;
		~oscControlFuncs = List.new;
		~midiDefs = List.new;
		~midiLearnCueIdx = nil;
		~midiLearnTransportAction = nil; // "go" | "goback" | "stepNext" | "stepPrev" | "stop" | "muteOsc"
		~midiLearnCallback = nil;
		~midiDeviceFilter = "";          // "" = all MIDI inputs, or exact "device — name" label
		~midiTransport = Dictionary.new; // machine-local (config/machine.json): actionStr -> Dictionary
		~externalCtrlCallback = nil;     // |kindStr, detailStr|
		~lastCcState = Dictionary.new;
		~cmdPeriodFunc = nil;

		// Per-cue audio trigger runtime state: triggerId -> IdentityDictionary
		~audioTriggerState = Dictionary.new;
		~activeAudioTriggers = List.new;

		// Callbacks (for UI / logging / tests)
		~listeners = IdentityDictionary[
			\cueChanged -> nil,    // |cueIdx, cueDict, fadeTime|
			\fadeProgress -> nil,  // |cueIdx, progress01|
			\triggerFired -> nil   // |triggerDict, cueId|
		];

		~on = { |self, key, func|
			self[\listeners][key.asSymbol] = func;
		};

		// --- JSON Project / Cuelist Load & Save ---

		~loadProjectDict = { |self, dict|
			var ver = dict["schemaVersion"] ?? { 1 };
			var targets, routes, channels, cuesArr;

			if (ver.asInteger != 1) {
				("WARNING [cuelist]: unexpected schemaVersion " ++ ver ++ " (expected 1); loading with defaults.").postln;
			};

			self.stopSequencer;
			self[\schemaVersion] = ver.asInteger;
			self[\projectName] = (dict["name"] ?? { "Untitled" }).asString;
			self[\projectData] = dict;

			// 1. Load OSC targets
			targets = dict["targets"];
			if (targets.isKindOf(SequenceableCollection)) {
				targets.do { |t|
					self[\osc].setTarget(
						t["id"] ?? { "default" },
						t["host"] ?? { "127.0.0.1" },
						t["port"] ?? { 9000 },
						t["maxRateHz"] ?? { 60.0 },
						t["defaultDeadband"] ?? { 0.002 },
						t["enabled"] ?? { true },
						t["appPreset"] ?? { "custom" }
					);
				};
			};

			// 2. Load channel metadata, input sources & saved calibrations
			channels = dict["channels"];
			if (channels.isKindOf(Dictionary)) {
				channels.keysValuesDo { |chKey, chCfg|
					var ch = chKey.asInteger;
					if ((ch >= 1) and: { ch <= self[\dsp][\numChannels] }) {
						if (chCfg["name"].notNil) { self[\dsp].setChannelName(ch, chCfg["name"]) };
						if (chCfg["hwBus"].notNil) {
							self[\dsp].setHwBus(ch, chCfg["hwBus"].asInteger + 1);
						};
						if (chCfg["inputSource"].notNil) {
							self[\dsp].setInputSource(ch, chCfg["inputSource"].asSymbol, chCfg["hwBus"]);
						};
						if (chCfg["calibration"].isKindOf(Dictionary)) {
							self[\cond].importCalibration(ch, chCfg["calibration"]);
						};
						if (chCfg["pitchConfThresh"].notNil) {
							self[\cond].setChannelConfig(ch, IdentityDictionary[\pitchConfThresh -> chCfg["pitchConfThresh"].asFloat]);
						};
						if (chCfg["metaCfg"].isKindOf(Dictionary)) {
							var mc = chCfg["metaCfg"];
							var sp = IdentityDictionary.new;
							["densityWindowSec", "maxDensityHz", "slewMs", "history", "phraseThreshDb", "phraseHoldSec"].do { |mk|
								if (mc[mk].notNil) { sp[mk.asSymbol] = mc[mk].asFloat };
							};
							if (sp.notEmpty) { self[\meta].setSpeedConfig(ch, sp) };
							if (mc["ctrlWindowSize"].notNil) {
								var ws = mc["ctrlWindowSize"].asInteger.clip(3, 200);
								self[\meta].trackController(ch, \loudness, ws);
								self[\meta].trackController(ch, \centroid, ws);
							};
						};
						if (self[\ml].notNil and: { chCfg["mlModel"].isKindOf(Dictionary) }) {
							self[\ml].importModel(ch, chCfg["mlModel"]);
						};
					};
				};
			};

			// 3. Load routing matrix
			self[\osc].clearRoutes;
			routes = dict["routes"];
			if (routes.isKindOf(SequenceableCollection)) {
				routes.do { |r| self[\osc].setRoute(r) };
			};

			// 4. Load cues list with safe defaults
			self[\cues].clear;
			cuesArr = dict["cues"];
			if (cuesArr.isKindOf(SequenceableCollection)) {
				cuesArr.do { |c, i|
					var cue = c.copy;
					if (cue["id"].isNil) { cue["id"] = ("cue_" ++ (i + 1)) };
					if (cue["name"].isNil) { cue["name"] = ("Cue " ++ (i + 1)) };
					if (cue["fadeTime"].isNil) { cue["fadeTime"] = 0.0 };
					self[\cues].add(cue);
				};
			};

			self[\currentCueIndex] = nil;
			self[\currentCueId] = nil;
			("[cuelist] Loaded '" ++ self[\projectName] ++ "' (schema v" ++ self[\schemaVersion]
				++ ", " ++ self[\cues].size ++ " cues, " ++ self[\osc][\routes].size ++ " routes).").postln;
			self
		};

		~loadFile = { |self, path|
			var dict = ~adJsonReadFile.value(path);
			self.loadProjectDict(dict)
		};

		~exportProjectDict = { |self|
			var targetsArr = List.new;
			var routesArr = List.new;
			var channelsDict = Dictionary.new;

			self[\osc][\targets].keys.asArray.sort.do { |tid|
				var t = self[\osc][\targets][tid];
				targetsArr.add(Dictionary[
					"id" -> t[\id],
					"host" -> (t[\baseHost] ?? { t[\host] }),
					"port" -> (t[\basePort] ?? { t[\port] }),
					"maxRateHz" -> t[\maxRateHz],
					"defaultDeadband" -> t[\defaultDeadband],
					"enabled" -> t[\enabled],
					"appPreset" -> (t[\appPreset] ?? { "custom" })
				]);
			};

			self[\osc][\routes].keys.asArray.sort.do { |rid|
				var r = self[\osc][\routes][rid];
				var rd = Dictionary[
					"id" -> r[\id],
					"ch" -> r[\ch],
					"source" -> r[\source],
					"mode" -> r[\mode].asString,
					"target" -> r[\target],
					"address" -> r[\address],
					"gate" -> r[\gate],
					"raw" -> r[\raw],
					"outMin" -> r[\outMin],
					"outMax" -> r[\outMax],
					"onsetBehavior" -> (r[\onsetBehavior] ?? { \bang }).asString,
					"pulseMs" -> (r[\pulseMs] ?? { 50.0 }).asFloat
				];
				if (r[\deadband].notNil) { rd["deadband"] = r[\deadband] };
				if (r[\maxRateHz].notNil) { rd["maxRateHz"] = r[\maxRateHz] };
				routesArr.add(rd);
			};

			self[\dsp][\numChannels].do { |i|
				var chId = i + 1;
				var chInfo = self[\dsp].getChannel(chId);
				if (chInfo.notNil) {
					var condCh = self[\cond][\channels][i];
					var metaCh = self[\meta][\channels][i];
					var sCfg = metaCh[\speedCfg];
					var lCtrl = metaCh[\controllers][\loudness];
					var chEntry = Dictionary[
						"name" -> chInfo[\name],
						"active" -> chInfo[\active],
						"hwBus" -> (chInfo[\hwBus] ?? { i }),
						"pitchConfThresh" -> (condCh[\pitchConfThresh] ?? { 0.65 }),
						"calibration" -> self[\cond].exportCalibration(chId),
						"metaCfg" -> Dictionary[
							"densityWindowSec" -> (sCfg[\densityWindowSec] ?? { 2.0 }),
							"maxDensityHz" -> (sCfg[\maxDensityHz] ?? { 12.0 }),
							"slewMs" -> (sCfg[\slewMs] ?? { 500.0 }),
							"history" -> (sCfg[\history] ?? { 7 }),
							"ctrlWindowSize" -> (if (lCtrl.notNil) { lCtrl[\windowSize] } { 15 }),
							"phraseThreshDb" -> (sCfg[\phraseThreshDb] ?? { -45.0 }),
							"phraseHoldSec" -> (sCfg[\phraseHoldSec] ?? { 0.6 })
						]
					];
					if (self[\ml].notNil) {
						var mlExport = self[\ml].exportModel(chId);
						if (mlExport.notNil) { chEntry["mlModel"] = mlExport };
					};
					channelsDict[chId.asString] = chEntry;
				};
			};

			Dictionary[
				"schemaVersion" -> self[\schemaVersion],
				"name" -> self[\projectName],
				"targets" -> targetsArr.asArray,
				"channels" -> channelsDict,
				"routes" -> routesArr.asArray,
				"cues" -> self[\cues].asArray
			]
		};

		~saveFile = { |self, path|
			~adJsonWriteFile.value(path, self.exportProjectDict, 2)
		};

		// --- Cue Resolution & Editing ---

		~resolveCueIndex = { |self, idOrIndex|
			if (idOrIndex.isKindOf(Number)) {
				var idx = idOrIndex.asInteger;
				if ((idx >= 0) and: { idx < self[\cues].size }) { idx } { nil }
			} {
				var targetStr = idOrIndex.asString;
				var found = nil;
				self[\cues].do { |c, i|
					if (found.isNil and: { c["id"].asString == targetStr }) { found = i };
				};
				found
			}
		};

		~getCue = { |self, idOrIndex|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.notNil) { self[\cues][idx] } { nil }
		};

		~addCue = { |self, cueDict|
			var c = cueDict.copy;
			if (c["id"].isNil) { c["id"] = ("cue_" ++ (self[\cues].size + 1)) };
			if (c["name"].isNil) { c["name"] = c["id"] };
			if (c["fadeTime"].isNil) { c["fadeTime"] = 0.0 };
			self[\cues].add(c);
			self[\cues].size - 1
		};

		~removeCue = { |self, idOrIndex|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.notNil) {
				self[\cues].removeAt(idx);
				if (self[\currentCueIndex] == idx) {
					self[\currentCueIndex] = nil;
					self[\currentCueId] = nil;
				} {
					if (self[\currentCueIndex].notNil and: { self[\currentCueIndex] > idx }) {
						self[\currentCueIndex] = self[\currentCueIndex] - 1;
					};
				};
				true
			} {
				false
			}
		};

		// Build a compact, UDP-safe (<3 KB) inspection summary of a single Cue for the Comparator UI
		~buildCueSummary = { |self, idOrIndex|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.isNil) {
				nil
			} {
				var c = self[\cues][idx];
				var dspD = if (c["dsp"].isKindOf(Dictionary)) { c["dsp"] } { Dictionary.new };
				var activeChs = dspD["activeChannels"] ?? { [] };
				var hwBus = if (dspD["hwBus"].isKindOf(Dictionary)) { dspD["hwBus"] } { Dictionary.new };
				var analyses = if (dspD["analyses"].isKindOf(Dictionary)) { dspD["analyses"] } { Dictionary.new };
				var gates = if (c["gates"].isKindOf(Dictionary)) { c["gates"] } { Dictionary.new };
				var openGates = List.new;
				var dspSum = Dictionary.new;
				var dspP = c["dspParams"];
				var condOv = c["conditioningOverrides"];
				var metaOv = c["metaOverrides"];
				var condChs = List.new;
				var metaChs = List.new;

				gates.keys.asArray.sort.do { |rid|
					if (gates[rid] == true) { openGates.add(rid.asString) };
				};
				if (dspP.isKindOf(Dictionary)) {
					dspP.keys.asArray.sort.do { |chKey|
						var pd = dspP[chKey];
						if (pd.isKindOf(Dictionary)) {
							var sub = Dictionary.new;
							["analysisGainDb", "hpfFreq", "hpfBypass", "lpfFreq", "lpfBypass", "gateThreshDb", "onsetMode", "pitchAlgo"].do { |pk|
								if (pd[pk].notNil) { sub[pk] = pd[pk] };
							};
							if (sub.notEmpty) { dspSum[chKey.asString] = sub };
						};
					};
				};
				if (condOv.isKindOf(Dictionary)) {
					condOv.keys.asArray.sort.do { |k| condChs.add(k.asString) };
				};
				if (metaOv.isKindOf(Dictionary)) {
					metaOv.keys.asArray.sort.do { |k| metaChs.add(k.asString) };
				};

				Dictionary[
					"index" -> idx,
					"id" -> (c["id"] ?? { "cue_" ++ (idx + 1) }),
					"name" -> (c["name"] ?? { c["id"] ?? { "Cue " ++ (idx + 1) } }),
					"fadeTime" -> (c["fadeTime"] ?? { 0.0 }),
					"autoFollowSec" -> c["autoFollowSec"],
					"autoFollowTarget" -> c["autoFollowTarget"],
					"midiTrigger" -> c["midiTrigger"],
					"oneShots" -> (c["oneShots"] ?? { [] }),
					"audioTriggers" -> (c["audioTriggers"] ?? { [] }),
					"activeChannels" -> activeChs.asArray,
					"hwBus" -> hwBus,
					"analyses" -> analyses,
					"dspHighlights" -> dspSum,
					"openGates" -> openGates.asArray,
					"totalGates" -> gates.size,
					"condChannels" -> condChs.asArray,
					"metaChannels" -> metaChs.asArray
				]
			}
		};

		// Import a Cue from an external Cuelist JSON file into the currently active Cuelist.
		//   mode: "insert" (insert at destIdx, or append if destIdx < 0) | "replace" (overwrite cues[destIdx])
		//   mergeDeps: if true, imports any missing OSC target/route definitions referenced by the Cue (non-destructive)
		~importCueFromFile = { |self, sourcePath, sourceCueIdx, destIdx = -1, mode = "insert", mergeDeps = true|
			var srcData, srcCues, srcCue, importedCue, finalIdx;
			var mergedTargets = 0, mergedRoutes = 0;

			if (File.exists(sourcePath).not) {
				Error("Source Cuelist not found: " ++ sourcePath).throw;
			};
			srcData = ~adJsonReadFile.value(sourcePath);
			srcCues = srcData["cues"];
			if (srcCues.isKindOf(SequenceableCollection).not or: { sourceCueIdx < 0 } or: { sourceCueIdx >= srcCues.size }) {
				Error("Source Cue index out of range: " ++ sourceCueIdx).throw;
			};

			// Guaranteed deep copy via RFC 8259 JSON round-trip
			srcCue = srcCues[sourceCueIdx];
			importedCue = ~adJsonParse.value(~adJsonStringify.value(srcCue, 0));

			// Optionally merge missing referenced OSC targets & routes from the source Cuelist
			if (mergeDeps) {
				var neededRouteIds = Set.new;
				var neededTargetIds = Set.new;
				var srcRoutes = srcData["routes"];
				var srcTargets = srcData["targets"];

				if (importedCue["gates"].isKindOf(Dictionary)) {
					importedCue["gates"].keysDo { |rid| neededRouteIds.add(rid.asString) };
				};
				if (importedCue["routeOverrides"].isKindOf(Dictionary)) {
					importedCue["routeOverrides"].keysDo { |rid| neededRouteIds.add(rid.asString) };
				};
				if (importedCue["oneShots"].isKindOf(SequenceableCollection)) {
					importedCue["oneShots"].do { |os|
						if (os.isKindOf(Dictionary) and: { os["target"].notNil }) {
							neededTargetIds.add(os["target"].asString);
						};
					};
				};
				if (srcRoutes.isKindOf(SequenceableCollection)) {
					srcRoutes.do { |r|
						if (r.isKindOf(Dictionary) and: { neededRouteIds.includes(r["id"].asString) }) {
							if (r["target"].notNil) { neededTargetIds.add(r["target"].asString) };
						};
					};
				};
				if (srcTargets.isKindOf(SequenceableCollection)) {
					srcTargets.do { |t|
						if (t.isKindOf(Dictionary)) {
							var tid = t["id"].asString;
							if (neededTargetIds.includes(tid) and: { self[\osc][\targets][tid].isNil }) {
								self[\osc].setTarget(
									tid,
									t["host"] ?? { "127.0.0.1" },
									t["port"] ?? { 9000 },
									t["maxRateHz"] ?? { 60.0 },
									t["defaultDeadband"] ?? { 0.002 },
									t["enabled"] ?? { true },
									t["appPreset"] ?? { "custom" }
								);
								mergedTargets = mergedTargets + 1;
							};
						};
					};
				};
				if (srcRoutes.isKindOf(SequenceableCollection)) {
					srcRoutes.do { |r|
						if (r.isKindOf(Dictionary)) {
							var rid = r["id"].asString;
							if (neededRouteIds.includes(rid) and: { self[\osc][\routes][rid].isNil }) {
								var rCopy = ~adJsonParse.value(~adJsonStringify.value(r, 0));
								rCopy["gate"] = false; // Stay closed until the imported Cue is explicitly recalled
								self[\osc].setRoute(rCopy);
								mergedRoutes = mergedRoutes + 1;
							};
						};
					};
				};
			};

			if ((mode.asString == "replace") and: { destIdx >= 0 } and: { destIdx < self[\cues].size }) {
				var oldId = self[\cues][destIdx]["id"];
				if (importedCue["id"].isNil) { importedCue["id"] = oldId };
				self[\cues][destIdx] = importedCue;
				if (self[\currentCueIndex] == destIdx) {
					self[\currentCueId] = importedCue["id"];
				};
				finalIdx = destIdx;
			} {
				// Ensure unique Cue ID when inserting
				var baseId = (importedCue["id"] ?? { "cue_imp" }).asString;
				var candId = baseId;
				var suffix = 2;
				var existingIds = self[\cues].collect { |x| x["id"].asString };
				while { existingIds.includesEqual(candId) } {
					candId = baseId ++ "_imp" ++ suffix;
					suffix = suffix + 1;
				};
				importedCue["id"] = candId;
				if (importedCue["name"].isNil) { importedCue["name"] = candId };
				if (importedCue["fadeTime"].isNil) { importedCue["fadeTime"] = 0.0 };

				if ((destIdx >= 0) and: { destIdx <= self[\cues].size }) {
					self[\cues].insert(destIdx, importedCue);
					if (self[\currentCueIndex].notNil and: { self[\currentCueIndex] >= destIdx }) {
						self[\currentCueIndex] = self[\currentCueIndex] + 1;
					};
					finalIdx = destIdx;
				} {
					self[\cues].add(importedCue);
					finalIdx = self[\cues].size - 1;
				};
			};

			Dictionary[
				"destIdx" -> finalIdx,
				"cueId" -> importedCue["id"],
				"cueName" -> importedCue["name"],
				"mergedTargets" -> mergedTargets,
				"mergedRoutes" -> mergedRoutes
			]
		};

		// Snapshot currently open/closed OSC Gates into an existing Cue
		~updateCueGatesFromRouter = { |self, idOrIndex|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.notNil) {
				var cue = self[\cues][idx];
				var gDict = Dictionary.new;
				self[\osc][\routes].keysValuesDo { |rid, r|
					gDict[rid.asString] = r[\gate].asBoolean;
				};
				cue["gates"] = gDict;
				true
			} {
				false
			}
		};

		// Capture full live state across ALL 5 steps:
		//   1. Audio Input (activeChannels, hwBus patch per active strip)
		//   2. Pre-processing & 3. Audio Analyses (all 6 checkboxes, blocks, all 36 DSP params & metaCfg)
		//   4. Conditioning / Learn (inMin/inMax, curves, median, attack/release, invert, pitchConfThresh)
		//   5. OSC Outputs (gates & route outMin/outMax ranges)
		~buildFullCueSnapshot = { |self, baseDict = nil|
			var cue = if (baseDict.notNil) { baseDict.copy } { Dictionary.new };
			var activeChs = List.new;
			var hwBusDict = Dictionary.new;
			var blocksDict = Dictionary.new;
			var analysesDict = Dictionary.new;
			var dspParamsDict = Dictionary.new;
			var condOvDict = Dictionary.new;
			var metaOvDict = Dictionary.new;
			var gatesDict = Dictionary.new;
			var routeOvDict = Dictionary.new;

			self[\dsp][\numChannels].do { |i|
				var chId = i + 1;
				var chInfo = self[\dsp].getChannel(chId);
				if (chInfo.notNil and: { chInfo[\active] }) {
					var pDict = Dictionary.new;
					var aDict = Dictionary.new;
					var condCh = self[\cond][\channels][i];
					var cal = self[\cond].exportCalibration(chId);
					var metaCh = self[\meta][\channels][i];
					var sCfg = metaCh[\speedCfg];
					var lCtrl = metaCh[\controllers][\loudness];

					activeChs.add(chId);
					hwBusDict[chId.asString] = ((chInfo[\hwBus] ?? { i }).asInteger + 1); // 1-based physical input
					blocksDict[chId.asString] = Dictionary[
						"pitch" -> chInfo[\blockActive][\pitch],
						"spectral" -> chInfo[\blockActive][\spectral],
						"mfccMel" -> chInfo[\blockActive][\mfccMel]
					];
					chInfo[\analyses].keysValuesDo { |ak, av| aDict[ak.asString] = av.asBoolean };
					analysesDict[chId.asString] = aDict;
					chInfo[\params].keysValuesDo { |pk, pv|
						if ((pk != \useExtBus) and: { pk != \inBus }) { pDict[pk.asString] = pv };
					};
					if (pDict.notEmpty) { dspParamsDict[chId.asString] = pDict };

					cal["_channel"] = Dictionary["pitchConfThresh" -> (condCh[\pitchConfThresh] ?? { 0.65 })];
					condOvDict[chId.asString] = cal;

					metaOvDict[chId.asString] = Dictionary[
						"densityWindowSec" -> (sCfg[\densityWindowSec] ?? { 2.0 }),
						"maxDensityHz" -> (sCfg[\maxDensityHz] ?? { 12.0 }),
						"slewMs" -> (sCfg[\slewMs] ?? { 500.0 }),
						"history" -> (sCfg[\history] ?? { 7 }),
						"ctrlWindowSize" -> (if (lCtrl.notNil) { lCtrl[\windowSize] } { 15 }),
						"phraseThreshDb" -> (sCfg[\phraseThreshDb] ?? { -45.0 }),
						"phraseHoldSec" -> (sCfg[\phraseHoldSec] ?? { 0.6 })
					];
				};
			};

			self[\osc][\routes].keysValuesDo { |rid, r|
				gatesDict[rid.asString] = r[\gate].asBoolean;
				routeOvDict[rid.asString] = Dictionary["outMin" -> r[\outMin], "outMax" -> r[\outMax]];
			};

			cue["dsp"] = Dictionary[
				"activeChannels" -> activeChs.asArray,
				"hwBus" -> hwBusDict,
				"blocks" -> blocksDict,
				"analyses" -> analysesDict
			];
			cue["dspParams"] = dspParamsDict;
			cue["conditioningOverrides"] = condOvDict;
			cue["metaOverrides"] = metaOvDict;
			cue["gates"] = gatesDict;
			cue["routeOverrides"] = routeOvDict;
			cue
		};

		~captureFullStateToCue = { |self, idOrIndex|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.notNil) {
				self[\cues][idx] = self.buildFullCueSnapshot(self[\cues][idx]);
				true
			} {
				false
			}
		};

		// Empty the current Cuelist cleanly (does not touch machine config or machine MIDI bindings)
		~clearCuelist = { |self, newName = "Nouveau Projet"|
			self.stopSequencer;
			self[\cues].clear;
			self[\currentCueIndex] = nil;
			self[\currentCueId] = nil;
			self[\projectName] = newName.asString;
			self
		};

		// Update Cue metadata (name, fadeTime, autoFollowSec, autoFollowTarget, oneShots, audioTriggers)
		~updateCueMetadata = { |self, idOrIndex, patchDict|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.notNil and: { patchDict.isKindOf(Dictionary) }) {
				var cue = self[\cues][idx];
				["name", "fadeTime", "autoFollowSec", "autoFollowTarget", "oneShots", "audioTriggers", "midiTrigger"].do { |k|
					if (patchDict.includesKey(k)) {
						cue[k] = patchDict[k];
					};
				};
				true
			} {
				false
			}
		};

		// Reorder a Cue from `fromIdx` to `toIdx` while preserving active Cue index tracking
		~moveCue = { |self, fromIdx, toIdx|
			var f = fromIdx.asInteger;
			var t = toIdx.asInteger;
			var n = self[\cues].size;
			if ((f >= 0) and: { f < n } and: { t >= 0 } and: { t < n } and: { f != t }) {
				var item = self[\cues].removeAt(f);
				var activeId = self[\currentCueId];
				self[\cues].insert(t, item);
				if (activeId.notNil) {
					self[\currentCueIndex] = self.resolveCueIndex(activeId);
				};
				true
			} {
				false
			}
		};

		// Deep-copy an existing Cue right after its current position
		~duplicateCue = { |self, idOrIndex|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.notNil) {
				var orig = self[\cues][idx];
				var copyJson = ~adJsonStringify.value(orig, 0);
				var cloned = ~adJsonParse.value(copyJson);
				var newId = (orig["id"].asString ++ "_copy_" ++ (Main.elapsedTime * 100).asInteger);
				var activeId = self[\currentCueId];
				cloned["id"] = newId;
				cloned["name"] = ((orig["name"] ?? { orig["id"] }).asString ++ " (copy)");
				self[\cues].insert(idx + 1, cloned);
				if (activeId.notNil) {
					self[\currentCueIndex] = self.resolveCueIndex(activeId);
				};
				idx + 1
			} {
				nil
			}
		};

		// --- Cue Recall, Fades, One-Shots, Auto-Follow & Audio Triggers ---

		~prCancelTimers = { |self|
			if (self[\fadeRoutine].notNil) {
				self[\fadeRoutine].stop;
				self[\fadeRoutine] = nil;
			};
			if (self[\autoFollowRoutine].notNil) {
				self[\autoFollowRoutine].stop;
				self[\autoFollowRoutine] = nil;
			};
		};

		~stopSequencer = { |self|
			self.prCancelTimers;
			self[\activeAudioTriggers].clear;
			self[\audioTriggerState].clear;
		};

		// Recall a Cue by 0-based index or String id. Optional fadeOverride overrides cue["fadeTime"].
		~go = { |self, idOrIndex, fadeOverride = nil|
			var idx = self.resolveCueIndex(idOrIndex);
			if (idx.isNil) {
				("WARNING [cuelist]: Cue not found: " ++ idOrIndex).postln;
				false
			} {
				var cue = self[\cues][idx];
				var fadeTime = (fadeOverride ?? { cue["fadeTime"] ?? { 0.0 } }).asFloat.max(0.0);
				var interpJobs = List.new;
				var dspSec, gatesSec, routeOv, dspParams, condOv, metaOv, oneShots, autoSec, audioTrigs;

				// Cancel any previous fade / auto-follow timer cleanly
				self.prCancelTimers;

				self[\currentCueIndex] = idx;
				self[\currentCueId] = cue["id"].asString;

				// 1. Step 1 (activeChannels, hwBus) + Step 3 (all 6 analyses & heavy blocks)
				dspSec = cue["dsp"];
				if (dspSec.isKindOf(Dictionary)) {
					var actCh = dspSec["activeChannels"];
					var hwBusMap = dspSec["hwBus"];
					var blocks = dspSec["blocks"];
					var analyses = dspSec["analyses"];
					if (actCh.isKindOf(SequenceableCollection)) {
						var actSet = actCh.collect(_.asInteger);
						self[\dsp][\numChannels].do { |i|
							var chId = i + 1;
							self[\dsp].setChannelActive(chId, actSet.includes(chId));
						};
					};
					if (hwBusMap.isKindOf(Dictionary)) {
						hwBusMap.keysValuesDo { |chKey, bus1Based|
							self[\dsp].setHwBus(chKey.asInteger, bus1Based.asInteger);
						};
					};
					if (blocks.isKindOf(Dictionary)) {
						blocks.keysValuesDo { |chKey, blkDict|
							var chId = chKey.asInteger;
							if (blkDict.isKindOf(Dictionary)) {
								blkDict.keysValuesDo { |blkName, isOn|
									self[\dsp].setBlockActive(chId, blkName.asSymbol, isOn.asBoolean);
								};
							};
						};
					};
					if (analyses.isKindOf(Dictionary)) {
						analyses.keysValuesDo { |chKey, aDict|
							var chId = chKey.asInteger;
							if (aDict.isKindOf(Dictionary)) {
								aDict.keysValuesDo { |aName, isOn|
									self[\dsp].setAnalysisEnabled(chId, aName.asSymbol, isOn.asBoolean);
								};
							};
						};
					};
				};

				// 2. Instant OSC Gates (0 ms latency, DSP remains hot)
				gatesSec = cue["gates"];
				if (gatesSec.isKindOf(Dictionary)) {
					gatesSec.keysValuesDo { |rid, isOpen|
						self[\osc].setGate(rid, isOpen.asBoolean);
					};
				};

				// 3. Collect numeric overrides for fadeTime interpolation (or apply immediately if fadeTime == 0)
				routeOv = cue["routeOverrides"];
				if (routeOv.isKindOf(Dictionary)) {
					routeOv.keysValuesDo { |rid, ov|
						var r = self[\osc].getRoute(rid);
						if (r.notNil and: { ov.isKindOf(Dictionary) }) {
							if (ov["outMin"].notNil) {
								var startV = r[\outMin];
								var endV = ov["outMin"].asFloat;
								if (fadeTime <= 0.001) {
									self[\osc].setRouteRange(rid, endV, nil);
								} {
									interpJobs.add({ |t| self[\osc].setRouteRange(rid, startV + ((endV - startV) * t), nil) });
								};
							};
							if (ov["outMax"].notNil) {
								var startV = r[\outMax];
								var endV = ov["outMax"].asFloat;
								if (fadeTime <= 0.001) {
									self[\osc].setRouteRange(rid, nil, endV);
								} {
									interpJobs.add({ |t| self[\osc].setRouteRange(rid, nil, startV + ((endV - startV) * t)) });
								};
							};
							if (ov["deadband"].notNil) { r[\deadband] = ov["deadband"].asFloat };
							if (ov["maxRateHz"].notNil) { r[\maxRateHz] = ov["maxRateHz"].asFloat };
						};
					};
				};

				dspParams = cue["dspParams"];
				if (dspParams.isKindOf(Dictionary)) {
					dspParams.keysValuesDo { |chKey, pDict|
						var chId = chKey.asInteger;
						var chState = self[\dsp].getChannel(chId);
						if (chState.notNil and: { pDict.isKindOf(Dictionary) }) {
							pDict.keysValuesDo { |pName, targetVal|
								var pSym = pName.asSymbol;
								if ((fadeTime <= 0.001) or: { discreteDspParams.includes(pSym) } or: { targetVal.isKindOf(Number).not }) {
									self[\dsp].setParam(chId, pSym, targetVal);
								} {
									var startV = chState[\params][pSym];
									var endV = targetVal.asFloat;
									if (startV.isNil or: { startV.isKindOf(Number).not }) {
										self[\dsp].setParam(chId, pSym, endV);
									} {
										startV = startV.asFloat;
										interpJobs.add({ |t|
											self[\dsp].setParam(chId, pSym, startV + ((endV - startV) * t));
										});
									};
								};
							};
						};
					};
				};

				condOv = cue["conditioningOverrides"];
				if (condOv.isKindOf(Dictionary)) {
					condOv.keysValuesDo { |chKey, descMap|
						var chId = chKey.asInteger;
						if (descMap.isKindOf(Dictionary)) {
							descMap.keysValuesDo { |descName, cfg|
								if (descName.asString == "_channel") {
									if (cfg.isKindOf(Dictionary) and: { cfg["pitchConfThresh"].notNil }) {
										var curP = (self[\cond][\channels][chId - 1][\pitchConfThresh] ?? { 0.65 }).asFloat;
										var endP = cfg["pitchConfThresh"].asFloat;
										if (fadeTime <= 0.001) {
											self[\cond].setChannelConfig(chId, IdentityDictionary[\pitchConfThresh -> endP]);
										} {
											interpJobs.add({ |t|
												self[\cond].setChannelConfig(chId, IdentityDictionary[\pitchConfThresh -> (curP + ((endP - curP) * t))]);
											});
										};
									};
								} {
									var dSym = descName.asSymbol;
									var curState = self[\cond].getDescState(chId, dSym);
									if (cfg.isKindOf(Dictionary)) {
										cfg.keysValuesDo { |k, targetVal|
											var kSym = k.asSymbol;
											var isNum = [\inMin, \inMax, \outMin, \outMax, \curvePower, \smoothAttackMs, \smoothReleaseMs].includes(kSym);
											if ((fadeTime <= 0.001) or: { isNum.not }) {
												var v = if (kSym == \curve) { targetVal.asSymbol } { targetVal };
												self[\cond].setDescConfig(chId, dSym, IdentityDictionary[kSym -> v]);
											} {
												var startV = (curState[kSym] ?? { targetVal }).asFloat;
												var endV = targetVal.asFloat;
												interpJobs.add({ |t|
													self[\cond].setDescConfig(chId, dSym, IdentityDictionary[kSym -> (startV + ((endV - startV) * t))]);
												});
											};
										};
									};
								};
							};
						};
					};
				};

				metaOv = cue["metaOverrides"];
				if (metaOv.isKindOf(Dictionary)) {
					metaOv.keysValuesDo { |chKey, mCfg|
						var chId = chKey.asInteger;
						if (mCfg.isKindOf(Dictionary)) {
							var curSCfg = self[\meta][\channels][chId - 1][\speedCfg];
							["densityWindowSec", "maxDensityHz", "slewMs", "phraseThreshDb", "phraseHoldSec"].do { |mk|
								if (mCfg[mk].notNil) {
									var mSym = mk.asSymbol;
									var startV = (curSCfg[mSym] ?? { mCfg[mk] }).asFloat;
									var endV = mCfg[mk].asFloat;
									if (fadeTime <= 0.001) {
										self[\meta].setSpeedConfig(chId, IdentityDictionary[mSym -> endV]);
									} {
										interpJobs.add({ |t|
											self[\meta].setSpeedConfig(chId, IdentityDictionary[mSym -> (startV + ((endV - startV) * t))]);
										});
									};
								};
							};
							if (mCfg["history"].notNil) {
								self[\meta].setSpeedConfig(chId, IdentityDictionary[\history -> mCfg["history"].asInteger]);
							};
							if (mCfg["ctrlWindowSize"].notNil) {
								var ws = mCfg["ctrlWindowSize"].asInteger.clip(3, 200);
								self[\meta].trackController(chId, \loudness, ws);
								self[\meta].trackController(chId, \centroid, ws);
							};
						};
					};
				};

				// Launch smooth fade Routine whenever fadeTime > 0 (drives interpJobs + UI fade bar)
				if (fadeTime > 0.001) {
					var stepDt = 1.0 / 30.0;
					var startTime = Main.elapsedTime;
					self[\fadeRoutine] = Routine({
						var finished = false;
						while { finished.not } {
							var elapsed = Main.elapsedTime - startTime;
							var t = (elapsed / fadeTime).clip(0.0, 1.0);
							interpJobs.do { |job| job.value(t) };
							if (self[\listeners][\fadeProgress].notNil) {
								self[\listeners][\fadeProgress].value(idx, t);
							};
							if (t >= 1.0) {
								finished = true;
							} {
								stepDt.wait;
							};
						};
						self[\fadeRoutine] = nil;
					}).play(SystemClock);
				};

				// 4. Priority Cue One-Shot OSC Messages (bypasses continuous rate-limiter)
				oneShots = cue["oneShots"];
				if (oneShots.isKindOf(SequenceableCollection)) {
					oneShots.do { |os|
						if (os.isKindOf(Dictionary)) {
							self[\osc].sendOneShot(
								os["target"] ?? { "default" },
								os["address"] ?? { "/cue/event" },
								os["args"],
								\oneshot
							);
						};
					};
				};

				// 5. Arm Cue Audio-Conditional Triggers
				self[\activeAudioTriggers].clear;
				self[\audioTriggerState].clear;
				audioTrigs = cue["audioTriggers"];
				if (audioTrigs.isKindOf(SequenceableCollection)) {
					audioTrigs.do { |tr, ti|
						var tid = (tr["id"] ?? { "atrig_" ++ ti }).asString;
						var copyTr = tr.copy;
						copyTr["id"] = tid;
						self[\activeAudioTriggers].add(copyTr);
						self[\audioTriggerState][tid] = IdentityDictionary[
							\holdStart -> nil,
							\lastFired -> -999.0,
							\firedCount -> 0
						];
					};
				};

				// 6. Schedule Timed Auto-Follow if configured
				autoSec = cue["autoFollowSec"];
				if (autoSec.isKindOf(Number) and: { autoSec.asFloat > 0.0 }) {
					var target = cue["autoFollowTarget"] ?? { idx + 1 };
					var delaySec = autoSec.asFloat;
					self[\autoFollowRoutine] = Routine({
						delaySec.wait;
						self[\autoFollowRoutine] = nil;
						if (self.resolveCueIndex(target).notNil) {
							self.go(target);
						};
					}).play(SystemClock);
				};

				if (self[\listeners][\cueChanged].notNil) {
					self[\listeners][\cueChanged].value(idx, cue, fadeTime);
				};

				true
			}
		};

		~nextCue = { |self, fadeOverride = nil|
			var targetIdx = if (self[\currentCueIndex].isNil) { 0 } { self[\currentCueIndex] + 1 };
			if (targetIdx < self[\cues].size) {
				self.go(targetIdx, fadeOverride)
			} {
				false
			}
		};

		~prevCue = { |self, fadeOverride = nil|
			var targetIdx = if (self[\currentCueIndex].isNil) { 0 } { (self[\currentCueIndex] - 1).max(0) };
			if (self[\cues].notEmpty) {
				self.go(targetIdx, fadeOverride)
			} {
				false
			}
		};

		// --- Audio-Conditional Trigger Evaluator ---

		~prCompare = { |self, val, opStr, thresh|
			switch (opStr.asString,
				">",  { val > thresh },
				">=", { val >= thresh },
				"<",  { val < thresh },
				"<=", { val <= thresh },
				"==", { (val - thresh).abs < 1e-6 },
				{ false }
			)
		};

		// Call on every incoming pipeline frame for channel `ch`
		~evaluateAudioTriggers = { |self, ch, chState, now|
			var toFire = nil;
			now = now ?? { Main.elapsedTime };

			if (self[\activeAudioTriggers].notEmpty) {
				self[\activeAudioTriggers].do { |tr|
					if (toFire.isNil and: { (tr["ch"] ?? { 1 }).asInteger == ch }) {
						var tid = tr["id"].asString;
						var st = self[\audioTriggerState][tid];
						var oneShot = (tr["oneShot"] ?? { true }).asBoolean;
						var cooldown = (tr["cooldownSec"] ?? { 1.0 }).asFloat;

						if ((oneShot and: { st[\firedCount] > 0 }).not and: { (now - st[\lastFired]) >= cooldown }) {
							var metric = (tr["metric"] ?? { "speed" }).asString;
							var useRaw = (tr["raw"] ?? { false }).asBoolean;
							var val = self[\osc].prResolveMetric(metric, chState, useRaw);
							if (val.isKindOf(Number)) {
								var op = tr["op"] ?? { ">" };
								var thresh = (tr["threshold"] ?? { 0.5 }).asFloat;
								var holdSec = (tr["holdSec"] ?? { 0.0 }).asFloat.max(0.0);
								var condMet = self.prCompare(val.asFloat, op, thresh);

								if (condMet) {
									if (st[\holdStart].isNil) { st[\holdStart] = now };
									if ((now - st[\holdStart]) >= holdSec) {
										st[\lastFired] = now;
										st[\firedCount] = st[\firedCount] + 1;
										st[\holdStart] = nil;
										toFire = tr;
									};
								} {
									st[\holdStart] = nil;
								};
							};
						};
					};
				};

				if (toFire.notNil) {
					var target = toFire["targetCue"] ?? { (self[\currentCueIndex] ?? { -1 }) + 1 };
					if (self[\listeners][\triggerFired].notNil) {
						self[\listeners][\triggerFired].value(toFire, self[\currentCueId]);
					};
					self.go(target);
				};
			};
		};

		// Wire unified AnalysisPipeline -> OSC Router + Audio-Conditional Triggers
		~attachToPipeline = { |self, pipe|
			pipe.on(\frame, { |ch, streamSym, data, chState|
				var now = Main.elapsedTime;
				var chInfo = self[\dsp].getChannel(ch);
				var anDict = if (chInfo.notNil) { chInfo[\analyses] } { nil };
				self[\osc].handleFrame(ch, streamSym, data, chState, now, anDict);
				self.evaluateAudioTriggers(ch, chState, now);
			});
			pipe.on(\onset, { |ch, evt, speedSt|
				self[\osc].handleOnset(ch, evt, speedSt);
			});
			pipe.on(\snapshot, { |ch, snapSym, snapData|
				self[\osc].handleSnapshot(ch, snapSym, snapData);
			});
		};

		// --- External OSC Control Listener ---

		~enableOscControl = { |self, recvPort = nil|
			self.disableOscControl;
			self[\oscControlFuncs].add(OSCFunc({ |msg|
				var target = msg[1];
				var fade = if (msg.size > 2) { msg[2].asFloat } { nil };
				if (target.notNil) {
					if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/cue/go " ++ target) };
					self.go(target, fade);
				};
			}, '/cue/go', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				var fade = if (msg.size > 1) { msg[1].asFloat } { nil };
				if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/cue/next") };
				self.nextCue(fade);
			}, '/cue/next', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				var fade = if (msg.size > 1) { msg[1].asFloat } { nil };
				if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/cue/prev") };
				self.prevCue(fade);
			}, '/cue/prev', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/cue/stop") };
				self.stopSequencer;
			}, '/cue/stop', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				if (msg.size >= 3) {
					if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/gate " ++ msg[1]) };
					self[\osc].setGate(msg[1].asString, msg[2].asFloat > 0.5);
				};
			}, '/gate', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				if (msg.size >= 3) {
					if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/dsp/channel " ++ msg[1]) };
					self[\dsp].setChannelActive(msg[1].asInteger, msg[2].asFloat > 0.5);
				};
			}, '/dsp/channel', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				if (msg.size >= 4) {
					if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/dsp/block " ++ msg[1] ++ " " ++ msg[2]) };
					self[\dsp].setBlockActive(msg[1].asInteger, msg[2].asSymbol, msg[3].asFloat > 0.5);
				};
			}, '/dsp/block', recvPort: recvPort));

			self[\oscControlFuncs].add(OSCFunc({ |msg|
				var mute = if (msg.size >= 2) { msg[1].asFloat > 0.5 } { (self[\osc][\globalMute] === true).not };
				self[\osc].setGlobalMute(mute);
				if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("osc", "/osc/mute " ++ if (mute) { 1 } { 0 }) };
			}, '/osc/mute', recvPort: recvPort));

			("[cuelist] External OSC control active on port " ++ (recvPort ?? { NetAddr.langPort })).postln;
		};

		~disableOscControl = { |self|
			self[\oscControlFuncs].do(_.free);
			self[\oscControlFuncs].clear;
		};

		// --- Optional MIDI Control Listener + Live MIDI Learn ---
		// Safe when called in headless environments without MIDI hardware if connectHardware=false.

		~listMidiSources = { |self|
			try {
				if (MIDIClient.initialized.not) { MIDIClient.init };
				MIDIClient.sources.collect { |ep| (ep.device.asString ++ " — " ++ ep.name.asString) }.asArray
			} {
				[]
			}
		};

		~setMidiDeviceFilter = { |self, devLabel|
			self[\midiDeviceFilter] = (devLabel ?? { "" }).asString;
			self[\midiDeviceFilter]
		};

		~prSrcAllowed = { |self, srcId|
			var filt = (self[\midiDeviceFilter] ?? { "" }).asString;
			if (filt.isEmpty) {
				true
			} {
				var ok = false;
				try {
					MIDIClient.sources.do { |ep|
						var lbl = ep.device.asString ++ " — " ++ ep.name.asString;
						if ((lbl == filt) and: { ep.uid == srcId }) { ok = true };
					};
				};
				ok
			}
		};

		~setMidiTransport = { |self, actionStr, trigDictOrNil|
			var act = actionStr.asString;
			if (trigDictOrNil.isNil) {
				self[\midiTransport].removeAt(act);
			} {
				if (trigDictOrNil.isKindOf(Dictionary)) {
					var copyD = trigDictOrNil.copy;
					if (copyD["mode"].isNil) { copyD["mode"] = "latch" };
					self[\midiTransport][act] = copyD;
				};
			};
			self[\midiTransport]
		};

		~setMidiTransportMode = { |self, actionStr, modeStr|
			var act = actionStr.asString;
			var mt = self[\midiTransport][act];
			if (mt.isKindOf(Dictionary)) {
				mt["mode"] = if (modeStr.asString == "toggle") { "toggle" } { "latch" };
			};
			self[\midiTransport]
		};

		~clearAllMidiTransport = { |self|
			self[\midiTransport].clear;
			self[\midiTransport]
		};

		~startMidiLearn = { |self, cueIdx, callback = nil|
			var idx = cueIdx.asInteger;
			if ((idx >= 0) and: { idx < self[\cues].size }) {
				if (self[\midiDefs].isEmpty) { self.enableMidiControl(true) };
				self[\midiLearnTransportAction] = nil;
				self[\midiLearnCueIdx] = idx;
				self[\midiLearnCallback] = callback;
				true
			} {
				false
			}
		};

		~startMidiTransportLearn = { |self, actionStr, callback = nil|
			var act = actionStr.asString;
			if (["go", "goback", "stepNext", "stepPrev", "stop", "muteOsc"].includesEqual(act)) {
				if (self[\midiDefs].isEmpty) { self.enableMidiControl(true) };
				self[\midiLearnCueIdx] = nil;
				self[\midiLearnTransportAction] = act;
				self[\midiLearnCallback] = callback;
				true
			} {
				false
			}
		};

		~stopMidiLearn = { |self|
			self[\midiLearnCueIdx] = nil;
			self[\midiLearnTransportAction] = nil;
			self[\midiLearnCallback] = nil;
		};

		~prCompleteMidiLearn = { |self, trigDict|
			var idx = self[\midiLearnCueIdx];
			var act = self[\midiLearnTransportAction];
			var cb = self[\midiLearnCallback];
			if (act.notNil) {
				var existing = self[\midiTransport][act];
				if (existing.isKindOf(Dictionary) and: { existing["mode"].notNil }) {
					trigDict["mode"] = existing["mode"];
				};
				self[\midiTransport][act] = trigDict;
				self[\midiLearnTransportAction] = nil;
				self[\midiLearnCallback] = nil;
				if (cb.notNil) { cb.value(act, trigDict) };
				true
			} {
				if (idx.notNil and: { idx >= 0 } and: { idx < self[\cues].size }) {
					self[\cues][idx]["midiTrigger"] = trigDict;
					self[\midiLearnCueIdx] = nil;
					self[\midiLearnCallback] = nil;
					if (cb.notNil) { cb.value(idx, trigDict) };
					true
				} {
					false
				}
			}
		};

		~prMatchMidiDict = { |self, mt, typeStr, num, chan|
			if (mt.isKindOf(Dictionary) and: { (mt["type"] ?? { "noteOn" }).asString == typeStr }) {
				var chOk = mt["chan"].isNil or: { mt["chan"].asInteger == chan };
				var key = switch (typeStr, "cc", { "cc" }, "program", { "program" }, { "note" });
				chOk and: { mt[key].notNil } and: { mt[key].asInteger == num }
			} {
				false
			}
		};

		~prDispatchMidiEvent = { |self, typeStr, num, chan, srcId, isRising, labelStr|
			if (self.prSrcAllowed(srcId)) {
				if ((self[\midiLearnCueIdx].notNil or: { self[\midiLearnTransportAction].notNil }) and: { isRising === true }) {
					var key = switch (typeStr, "cc", { "cc" }, "program", { "program" }, { "note" });
					self.prCompleteMidiLearn(Dictionary["type" -> typeStr, key -> num.asInteger, "chan" -> chan.asInteger, "mode" -> "latch"]);
				} {
					if (self[\midiLearnCueIdx].isNil and: { self[\midiLearnTransportAction].isNil }) {
						if (isRising and: { self[\externalCtrlCallback].notNil }) {
							self[\externalCtrlCallback].value("midi", labelStr ++ " ch" ++ (chan + 1));
						};
						// 1. Machine-level Cuelist Transport MIDI bindings (respects Latch vs Toggle per action)
						self[\midiTransport].keysValuesDo { |act, mt|
							if (self.prMatchMidiDict(mt, typeStr, num, chan)) {
								var mode = (mt["mode"] ?? { "latch" }).asString;
								if (act == "muteOsc") {
									if (mode == "toggle") {
										if (isRising) {
											self[\osc].setGlobalMute((self[\osc][\globalMute] === true).not);
											if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("midi", "mute toggle") };
										};
									} {
										// Latch (momentary / gate follow): high = muted, low = unmuted
										self[\osc].setGlobalMute(isRising === true);
										if (self[\externalCtrlCallback].notNil) { self[\externalCtrlCallback].value("midi", "mute " ++ if (isRising) { "1" } { "0" }) };
									};
								} {
									// Trigger actions (go/goback/stepNext/stepPrev/stop):
									//   latch  = rising edge only (push button / Note On / CC >= 64)
									//   toggle = every edge (rising AND falling — for latching foot pedals sending 127 then 0)
									var shouldFire = (mode == "toggle") or: { isRising === true };
									if (shouldFire) {
										switch (act,
											"go", { self.nextCue },
											"goback", { self.prevCue },
											"stepNext", { self.nextCue(0.0) },
											"stepPrev", { self.prevCue(0.0) },
											"stop", { self.stopSequencer }
										);
									};
								};
							};
						};
						// 2. Per-Cue direct MIDI triggers
						self[\cues].do { |cue, idx|
							var mt = cue["midiTrigger"];
							if (self.prMatchMidiDict(mt, typeStr, num, chan)) {
								var mode = (mt["mode"] ?? { "latch" }).asString;
								if ((mode == "toggle") or: { isRising === true }) {
									self.go(idx);
								};
							};
						};
					};
				};
			};
		};

		~enableMidiControl = { |self, connectHardware = true|
			self.disableMidiControl;
			if (connectHardware) {
				try {
					if (MIDIClient.initialized.not) { MIDIClient.init };
					MIDIIn.connectAll;
				} { |err|
					("WARNING [cuelist]: MIDI init skipped (" ++ err.errorString ++ ")").postln;
				};
			};

			self[\midiDefs].add(MIDIdef.noteOn(\ad_cue_noteOn, { |vel, note, chan, src|
				if (vel > 0) {
					self.prDispatchMidiEvent("noteOn", note, chan, src, true, "Note " ++ note);
				} {
					self.prDispatchMidiEvent("noteOn", note, chan, src, false, "NoteOff " ++ note);
				};
			}));

			self[\midiDefs].add(MIDIdef.noteOff(\ad_cue_noteOff, { |vel, note, chan, src|
				self.prDispatchMidiEvent("noteOn", note, chan, src, false, "NoteOff " ++ note);
			}));

			self[\midiDefs].add(MIDIdef.cc(\ad_cue_cc, { |val, num, chan, src|
				var key = src.asString ++ ":" ++ chan.asString ++ ":" ++ num.asString;
				var wasHigh = self[\lastCcState][key] === true;
				var isHigh = val >= 64;
				if (isHigh != wasHigh) {
					self[\lastCcState][key] = isHigh;
					self.prDispatchMidiEvent("cc", num, chan, src, isHigh, "CC " ++ num);
				};
			}));

			self[\midiDefs].add(MIDIdef.program(\ad_cue_program, { |prog, chan, src|
				self.prDispatchMidiEvent("program", prog, chan, src, true, "PC " ++ prog);
			}));
		};

		~disableMidiControl = { |self|
			self[\midiDefs].do(_.free);
			self[\midiDefs].clear;
		};

		~cleanup = { |self|
			self.stopSequencer;
			self.disableOscControl;
			self.disableMidiControl;
			if (self[\cmdPeriodFunc].notNil) {
				CmdPeriod.remove(self[\cmdPeriodFunc]);
				self[\cmdPeriodFunc] = nil;
			};
		};
	};

	eng[\cmdPeriodFunc] = { eng.cleanup };
	CmdPeriod.add(eng[\cmdPeriodFunc]);
	eng.know = true;
	eng
};
)
