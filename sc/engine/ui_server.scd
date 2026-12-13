// analysis-and-descriptors — Internal UI OSC Server (sclang <-> WS/OSC Bridge)
//
// Single source of truth for the decoupled web UI:
//   - Receives `/ui/cmd/*` commands on UDP `recvPort` (default 57121)
//   - Pushes authoritative JSON state snapshots (`/ui/state/snapshot`), 16-ch overview
//     meters (`/ui/telem/overview`), focused channel 30 Hz curves (`/ui/telem/focus`),
//     instant onset flashes (`/ui/telem/onset`), and outgoing external OSC monitor logs
//     (`/ui/osc/log`) to the bridge on UDP `uiHost:uiPort` (default 127.0.0.1:57122).
//   - Engine runs 100% headless even if no bridge or browser is connected.

(
~adCreateUiServer = { |server, dsp, cond, meta, pipe, router, cuelist,
		recvPort = 57121, uiHost = "127.0.0.1", uiPort = 57122, currentFilePath = nil,
		machineConfig = nil, rebootAudioFunc = nil, shutdownFunc = nil, cuesDir = nil|
	var ui = Environment.make;

	ui.use {
		~server = server;
		~dsp = dsp;
		~cond = cond;
		~meta = meta;
		~pipe = pipe;
		~router = router;
		~cuelist = cuelist;
		~machineConfig = machineConfig;
		~rebootAudioFunc = rebootAudioFunc;
		~shutdownFunc = shutdownFunc;
		~cuesDir = cuesDir ?? { PathName(thisProcess.nowExecutingPath ? "").pathOnly.dirname.dirname +/+ "cues" };
		~samplesDir = if (~cuesDir.notNil and: { ~cuesDir.size > 0 }) {
			~cuesDir.dirname +/+ "audio_samples"
		} {
			PathName(thisProcess.nowExecutingPath ? "").pathOnly.dirname.dirname +/+ "audio_samples"
		};

		~recvPort = recvPort.asInteger;
		~uiAddr = NetAddr(uiHost.asString, uiPort.asInteger);
		~currentFilePath = currentFilePath;
		~focusCh = 1;
		~testSourceActive = Array.fill(dsp[\numChannels], false);
		~testSourceSel = Array.fill(dsp[\numChannels], { "0" });
		~learnActive = Array.fill(dsp[\numChannels], false);
		~dirtyCue = false;
		~dirtyFile = false;

		~oscFuncs = List.new;
		~telemRoutine = nil;
		~lastOscLogPerAddr = Dictionary.new;
		~cmdPeriodFunc = nil;

		// Build compact, UDP-safe (<8 KB) authoritative JSON state snapshot
		~buildSnapshotDict = { |self|
			var numCh = self[\dsp][\numChannels];
			var channelsArr = Array.fill(numCh, { |i|
				var chId = i + 1;
				var chInfo = self[\dsp].getChannel(chId);
				var pDict = Dictionary.new;
				if (chInfo.notNil) {
					var aDict = Dictionary.new;
					// Only embed the 36 DSP params for the focused strip to keep UDP snapshots well under macOS's 9216-byte datagram limit even with 16 active strips
					if (chId == self[\focusCh]) {
						chInfo[\params].keysValuesDo { |k, v| pDict[k.asString] = v };
					};
					if (chInfo[\analyses].notNil) {
						chInfo[\analyses].keysValuesDo { |k, v| aDict[k.asString] = v.asBoolean };
					};
					Dictionary[
						"ch" -> chId,
						"hwBus" -> ((chInfo[\hwBus] ?? { i }).asInteger + 1),
						"name" -> chInfo[\name],
						"active" -> chInfo[\active],
						"analyses" -> aDict,
						"blocks" -> Dictionary[
							"pitch" -> chInfo[\blockActive][\pitch],
							"spectral" -> chInfo[\blockActive][\spectral],
							"mfccMel" -> chInfo[\blockActive][\mfccMel]
						],
						"learning" -> self[\learnActive][i],
						"testSource" -> self[\testSourceActive][i],
						"testSourceSel" -> self[\testSourceSel][i],
						"params" -> pDict
					]
				} {
					Dictionary[
						"ch" -> chId,
						"hwBus" -> chId,
						"name" -> ("Tranche " ++ chId),
						"active" -> false,
						"analyses" -> Dictionary["loudness" -> true, "onset" -> true, "pitch" -> false, "spectral" -> false, "mfccMel" -> false, "meta" -> true, "ml" -> false],
						"blocks" -> Dictionary["pitch" -> false, "spectral" -> false, "mfccMel" -> false],
						"learning" -> false,
						"testSource" -> false,
						"testSourceSel" -> self[\testSourceSel][i],
						"params" -> pDict
					]
				}
			});

			// Compact UI-only Cue summaries (full DSP/conditioning/meta/route snapshots remain intact inside self[\cuelist][\cues] & saved JSON)
			var cuesSummaryArr = self[\cuelist][\cues].collect { |c|
				var cd = Dictionary[
					"id" -> c["id"],
					"name" -> c["name"],
					"fadeTime" -> (c["fadeTime"] ?? { 0.0 })
				];
				if (c["autoFollowSec"].notNil) { cd["autoFollowSec"] = c["autoFollowSec"] };
				if (c["autoFollowTarget"].notNil) { cd["autoFollowTarget"] = c["autoFollowTarget"] };
				if (c["oneShots"].notNil) { cd["oneShots"] = c["oneShots"] };
				if (c["audioTriggers"].notNil) { cd["audioTriggers"] = c["audioTriggers"] };
				if (c["midiTrigger"].notNil) { cd["midiTrigger"] = c["midiTrigger"] };
				cd
			}.asArray;

			var targetsArr = List.new;
			var routesArr = List.new;

			self[\router][\targets].keys.asArray.sort.do { |tid|
				var t = self[\router][\targets][tid];
				targetsArr.add(Dictionary[
					"id" -> t[\id],
					"host" -> t[\host],
					"port" -> t[\port],
					"maxRateHz" -> t[\maxRateHz],
					"defaultDeadband" -> t[\defaultDeadband],
					"enabled" -> t[\enabled],
					"appPreset" -> (t[\appPreset] ?? { "custom" })
				]);
			};

			self[\router][\routes].keys.asArray.sort.do { |rid|
				var r = self[\router][\routes][rid];
				routesArr.add(Dictionary[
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
				]);
			};

			Dictionary[
				"projectName" -> self[\cuelist][\projectName],
				"filePath" -> (self[\currentFilePath] ?? { "" }),
				"cuesDir" -> self[\cuesDir],
				"maxPhysicalInputs" -> ((self[\server].options.numInputBusChannels ?? { 16 }).asInteger),
				"currentCueIndex" -> self[\cuelist][\currentCueIndex],
				"currentCueId" -> self[\cuelist][\currentCueId],
				"focusCh" -> self[\focusCh],
				"oscMuted" -> (self[\router][\globalMute] === true),
				"dirtyCue" -> (self[\dirtyCue] === true),
				"dirtyFile" -> (self[\dirtyFile] === true),
				"midiLearningCue" -> (self[\cuelist][\midiLearnCueIdx] ?? { -1 }),
				"midiLearningTransport" -> (self[\cuelist][\midiLearnTransportAction] ?? { "" }),
				"midiDeviceFilter" -> (self[\cuelist][\midiDeviceFilter] ?? { "" }),
				"midiTransport" -> self[\cuelist][\midiTransport],
				"sampleRate" -> (self[\server].sampleRate ?? { 48000.0 }),
				"cpuAvg" -> ((self[\server].avgCPU ?? { 0.0 }).round(0.1)),
				"cues" -> cuesSummaryArr,
				"targets" -> targetsArr.asArray,
				"routes" -> routesArr.asArray,
				"channels" -> channelsArr,
				"oscStats" -> Dictionary[
					"sentContinuous" -> self[\router][\stats][\sentContinuous],
					"sentPriority" -> self[\router][\stats][\sentPriority],
					"droppedRate" -> self[\router][\stats][\droppedRate],
					"droppedDeadband" -> self[\router][\stats][\droppedDeadband],
					"droppedGate" -> self[\router][\stats][\droppedGate]
				]
			]
		};

		~pushCuelistFiles = { |self|
			var dir = self[\cuesDir];
			var files = List.new;
			if (dir.notNil and: { File.exists(dir) }) {
				PathName(dir).files.do { |pn|
					if (pn.extension == "json") {
						files.add(pn.fileName);
					};
				};
			};
			self[\uiAddr].sendMsg('/ui/cuelist/files', ~adJsonStringify.value(files.asArray.sort, 0));
		};

		// Cross-platform Move to Trash (never empties Trash, zero external dependencies):
		//   macOS   -> ~/.Trash/ (with collision-safe suffix)
		//   Linux   -> FreeDesktop ~/.local/share/Trash/{files,info}
		//   Windows -> Recycle Bin via PowerShell SendToRecycleBin
		~moveFileToTrash = { |self, fullPath|
			var safeArg = fullPath.asString.replace("'", "'\"'\"'");
			var pyCmd = "python3 -c '"
				++ "import datetime, os, pathlib, platform, shutil, subprocess, sys, urllib.parse\n"
				++ "src = pathlib.Path(sys.argv[1]).resolve()\n"
				++ "if not src.is_file():\n"
				++ "  print(\"ERR:not_found\"); sys.exit(0)\n"
				++ "sysname = platform.system()\n"
				++ "try:\n"
				++ "  if sysname == \"Darwin\":\n"
				++ "    trash = pathlib.Path.home() / \".Trash\"\n"
				++ "    trash.mkdir(parents=True, exist_ok=True)\n"
				++ "    dst = trash / src.name\n"
				++ "    i = 2\n"
				++ "    while dst.exists():\n"
				++ "      dst = trash / f\"{src.stem}_{i}{src.suffix}\"; i += 1\n"
				++ "    shutil.move(str(src), str(dst))\n"
				++ "    print(\"OK:\" + str(dst))\n"
				++ "  elif sysname == \"Linux\":\n"
				++ "    xdg = pathlib.Path(os.environ.get(\"XDG_DATA_HOME\", str(pathlib.Path.home() / \".local/share\")))\n"
				++ "    tfiles = xdg / \"Trash\" / \"files\"; tinfo = xdg / \"Trash\" / \"info\"\n"
				++ "    tfiles.mkdir(parents=True, exist_ok=True); tinfo.mkdir(parents=True, exist_ok=True)\n"
				++ "    dst = tfiles / src.name\n"
				++ "    i = 2\n"
				++ "    while dst.exists():\n"
				++ "      dst = tfiles / f\"{src.stem}_{i}{src.suffix}\"; i += 1\n"
				++ "    info_path = tinfo / (dst.name + \".trashinfo\")\n"
				++ "    ts = datetime.datetime.now().strftime(\"%Y-%m-%dT%H:%M:%S\")\n"
				++ "    info_path.write_text(f\"[Trash Info]\\nPath={urllib.parse.quote(str(src))}\\nDeletionDate={ts}\\n\", encoding=\"utf-8\")\n"
				++ "    shutil.move(str(src), str(dst))\n"
				++ "    print(\"OK:\" + str(dst))\n"
				++ "  elif sysname == \"Windows\":\n"
				++ "    ps = \"Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($args[0], \\x27OnlyErrorDialogs\\x27, \\x27SendToRecycleBin\\x27)\"\n"
				++ "    subprocess.run([\"powershell\", \"-NoProfile\", \"-Command\", ps, str(src)], check=True)\n"
				++ "    print(\"OK:RecycleBin\")\n"
				++ "  else:\n"
				++ "    print(\"ERR:unsupported_os\")\n"
				++ "except Exception as e:\n"
				++ "  print(\"ERR:\" + str(e))\n"
				++ "' '" ++ safeArg ++ "'";
			var out = try { pyCmd.unixCmdGetStdOut.stripWhiteSpace } { "ERR:exec_failed" };
			out
		};

		// Apply one of the 6 musical instrument strip presets (Steps 2, 3, Meta & starter ML classes).
		// Never touches machine.json, OSC targets/routes, or already-trained ML datasets.
		~applyStripPreset = { |self, ch, presetId|
			var cId = ch.asInteger.clip(1, self[\dsp][\numChannels]);
			var pid = presetId.asString.toLower;
			var presets = Dictionary[
				"voice" -> Dictionary[
					"label" -> "Voix (Voyelles & Consonnes)",
					"analyses" -> Dictionary[\loudness -> true, \onset -> true, \pitch -> true, \spectral -> true, \mfccMel -> false, \meta -> true, \ml -> false],
					"params" -> Dictionary[
						\hpfBypass -> 0, \hpfFreq -> 85.0, \lpfBypass -> 1, \lpfFreq -> 18000.0,
						\gateThreshDb -> -62.0, \gateHystDb -> 3.0, \gateAttackMs -> 2.0, \gateReleaseMs -> 90.0,
						\onsetMode -> 2, \onsetMetric -> 2, \specThresh -> 0.45, \antibisMs -> 80.0, \proba -> 100.0,
						\pitchAlgo -> 3, \pitchMinFreq -> 75.0, \pitchMaxFreq -> 1200.0,
						\specMinFreq -> 80.0, \specMaxFreq -> 12000.0
					],
					"pitchConfThresh" -> 0.60,
					"meta" -> IdentityDictionary[\phraseThreshDb -> -52.0, \phraseHoldSec -> 0.45, \densityWindowSec -> 2.0, \slewMs -> 300.0],
					"mlCfg" -> IdentityDictionary[\smoothFrames -> 2, \minConf -> 0.55, \minLoudDb -> -55.0],
					"mlClasses" -> ["Voyelles", "Fricatives (s,ch,f)", "Plosives (p,t,k)"]
				],
				"strings" -> Dictionary[
					"label" -> "Cordes frottées",
					"analyses" -> Dictionary[\loudness -> true, \onset -> true, \pitch -> true, \spectral -> true, \mfccMel -> false, \meta -> true, \ml -> false],
					"params" -> Dictionary[
						\hpfBypass -> 0, \hpfFreq -> 50.0, \lpfBypass -> 1, \lpfFreq -> 18000.0,
						\gateThreshDb -> -68.0, \gateHystDb -> 3.0, \gateAttackMs -> 3.0, \gateReleaseMs -> 120.0,
						\onsetMode -> 2, \onsetMetric -> 2, \specThresh -> 0.50, \antibisMs -> 120.0, \proba -> 100.0,
						\pitchAlgo -> 2, \pitchMinFreq -> 55.0, \pitchMaxFreq -> 2500.0,
						\specMinFreq -> 55.0, \specMaxFreq -> 14000.0
					],
					"pitchConfThresh" -> 0.65,
					"meta" -> IdentityDictionary[\phraseThreshDb -> -55.0, \phraseHoldSec -> 0.70, \densityWindowSec -> 2.5, \slewMs -> 450.0],
					"mlCfg" -> IdentityDictionary[\smoothFrames -> 5, \minConf -> 0.55, \minLoudDb -> -58.0],
					"mlClasses" -> ["Arco", "Pizz", "Sul Pont", "Bruit"]
				],
				"percussion" -> Dictionary[
					"label" -> "Percussions / Batterie",
					"analyses" -> Dictionary[\loudness -> true, \onset -> true, \pitch -> false, \spectral -> true, \mfccMel -> false, \meta -> true, \ml -> false],
					"params" -> Dictionary[
						\hpfBypass -> 0, \hpfFreq -> 35.0, \lpfBypass -> 1, \lpfFreq -> 20000.0,
						\gateThreshDb -> -60.0, \gateHystDb -> 4.0, \gateAttackMs -> 1.0, \gateReleaseMs -> 50.0,
						\onsetMode -> 0, \slideAttackMs -> 2.0, \slideDecayMs -> 35.0, \grainerGain -> 4.5, \grainerThresh -> 38.0, \antibisMs -> 45.0, \proba -> 100.0,
						\specMinFreq -> 40.0, \specMaxFreq -> 18000.0
					],
					"pitchConfThresh" -> 0.70,
					"meta" -> IdentityDictionary[\phraseThreshDb -> -50.0, \phraseHoldSec -> 0.50, \densityWindowSec -> 2.0, \maxDensityHz -> 16.0, \slewMs -> 250.0],
					"mlCfg" -> IdentityDictionary[\smoothFrames -> 2, \minConf -> 0.55, \minLoudDb -> -52.0],
					"mlClasses" -> ["Peau / Fut", "Rim / Bois", "Cymbale / Metal"]
				],
				"winds" -> Dictionary[
					"label" -> "Vents / Cuivres",
					"analyses" -> Dictionary[\loudness -> true, \onset -> true, \pitch -> true, \spectral -> true, \mfccMel -> false, \meta -> true, \ml -> false],
					"params" -> Dictionary[
						\hpfBypass -> 0, \hpfFreq -> 70.0, \lpfBypass -> 1, \lpfFreq -> 18000.0,
						\gateThreshDb -> -64.0, \gateHystDb -> 3.0, \gateAttackMs -> 3.0, \gateReleaseMs -> 110.0,
						\onsetMode -> 1, \ampOnThresh -> 5.5, \ampOffThresh -> 2.5, \ampFloor -> -58.0, \antibisMs -> 110.0, \proba -> 100.0,
						\pitchAlgo -> 2, \pitchMinFreq -> 70.0, \pitchMaxFreq -> 2200.0,
						\specMinFreq -> 70.0, \specMaxFreq -> 14000.0
					],
					"pitchConfThresh" -> 0.65,
					"meta" -> IdentityDictionary[\phraseThreshDb -> -52.0, \phraseHoldSec -> 0.65, \densityWindowSec -> 2.5, \slewMs -> 400.0],
					"mlCfg" -> IdentityDictionary[\smoothFrames -> 4, \minConf -> 0.55, \minLoudDb -> -55.0],
					"mlClasses" -> ["Son droit", "Souffle / Air", "Multiphonique"]
				],
				"piano" -> Dictionary[
					"label" -> "Piano / Polyphonique",
					"analyses" -> Dictionary[\loudness -> true, \onset -> true, \pitch -> false, \spectral -> true, \mfccMel -> false, \meta -> true, \ml -> false],
					"params" -> Dictionary[
						\hpfBypass -> 0, \hpfFreq -> 35.0, \lpfBypass -> 1, \lpfFreq -> 18000.0,
						\gateThreshDb -> -68.0, \gateHystDb -> 3.0, \gateAttackMs -> 2.0, \gateReleaseMs -> 160.0,
						\onsetMode -> 1, \ampOnThresh -> 5.0, \ampOffThresh -> 2.5, \ampFloor -> -62.0, \antibisMs -> 65.0, \proba -> 100.0,
						\specMinFreq -> 35.0, \specMaxFreq -> 15000.0
					],
					"pitchConfThresh" -> 0.70,
					"meta" -> IdentityDictionary[\phraseThreshDb -> -56.0, \phraseHoldSec -> 0.80, \densityWindowSec -> 2.5, \slewMs -> 450.0],
					"mlCfg" -> IdentityDictionary[\smoothFrames -> 4, \minConf -> 0.55, \minLoudDb -> -58.0],
					"mlClasses" -> ["Grave", "Medium", "Aigu / Percussif"]
				],
				"electronic" -> Dictionary[
					"label" -> "Bus Electro / Mix",
					"analyses" -> Dictionary[\loudness -> true, \onset -> true, \pitch -> false, \spectral -> true, \mfccMel -> false, \meta -> true, \ml -> false],
					"params" -> Dictionary[
						\hpfBypass -> 0, \hpfFreq -> 28.0, \lpfBypass -> 1, \lpfFreq -> 20000.0,
						\gateThreshDb -> -78.0, \gateHystDb -> 3.0, \gateAttackMs -> 2.0, \gateReleaseMs -> 100.0,
						\onsetMode -> 2, \onsetMetric -> 2, \specThresh -> 0.45, \antibisMs -> 75.0, \proba -> 100.0,
						\specMinFreq -> 25.0, \specMaxFreq -> 20000.0
					],
					"pitchConfThresh" -> 0.65,
					"meta" -> IdentityDictionary[\phraseThreshDb -> -58.0, \phraseHoldSec -> 0.60, \densityWindowSec -> 3.0, \maxDensityHz -> 14.0, \slewMs -> 350.0],
					"mlCfg" -> IdentityDictionary[\smoothFrames -> 5, \minConf -> 0.55, \minLoudDb -> -60.0],
					"mlClasses" -> ["Pad / Nappe", "Rythmique", "Noise / Texture"]
				]
			];
			var spec = presets[pid];
			if (spec.isNil) {
				self.notify("error", "Preset inconnu : " ++ pid);
				false
			} {
				var ml = self[\pipe][\ml];
				self[\dsp].setChannelActive(cId, true);
				spec["analyses"].keysValuesDo { |aSym, on|
					self[\dsp].setAnalysisEnabled(cId, aSym, on);
				};
				spec["params"].keysValuesDo { |pSym, pVal|
					self[\dsp].setParam(cId, pSym, pVal);
				};
				if (spec["pitchConfThresh"].notNil) {
					self[\cond].setChannelConfig(cId, IdentityDictionary[\pitchConfThresh -> spec["pitchConfThresh"]]);
				};
				if (spec["meta"].notNil) {
					self[\meta].setSpeedConfig(cId, spec["meta"]);
				};
				if (ml.notNil) {
					if (spec["mlCfg"].notNil) { ml.setConfig(cId, spec["mlCfg"]) };
					if (spec["mlClasses"].notNil) { ml.seedStarterClasses(cId, spec["mlClasses"]) };
				};
				self.notify("ok", "Preset " ++ spec["label"] ++ " appliqué (T" ++ cId ++ ") — lancez ● Learn");
				self.pushSnapshot;
				self.pushCondState(cId);
				self.pushMlState(cId);
				true
			}
		};

		~pushAudioSamples = { |self|
			var dir = self[\samplesDir];
			var files = List.new;
			if (dir.notNil and: { File.exists(dir) }) {
				PathName(dir).files.do { |pn|
					var ext = pn.extension.toLower;
					if (["wav", "aif", "aiff"].includesEqual(ext)) {
						files.add(pn.fileName);
					};
				};
			};
			self[\uiAddr].sendMsg('/ui/test/files', ~adJsonStringify.value(files.asArray.sort, 0));
		};

		~pushUdpThroughput = { |self|
			var tp = self[\router].getThroughput;
			self[\uiAddr].sendMsg('/ui/telem/udp',
				tp[\total].asInteger,
				~adJsonStringify.value(tp[\perTarget], 0)
			);
		};

		~pushCondState = { |self, ch|
			var cId = (ch ?? { self[\focusCh] }).asInteger.clip(1, self[\dsp][\numChannels]);
			var chDict = self[\cond][\channels][cId - 1];
			var metaCh = self[\meta][\channels][cId - 1];
			var sCfg = metaCh[\speedCfg];
			var lCtrl = metaCh[\controllers][\loudness];
			var cal = self[\cond].exportCalibration(cId);
			var payload = Dictionary[
				"ch" -> cId,
				"pitchConfThresh" -> (chDict[\pitchConfThresh] ?? { 0.65 }),
				"metaCfg" -> Dictionary[
					"densityWindowSec" -> (sCfg[\densityWindowSec] ?? { 2.0 }),
					"maxDensityHz" -> (sCfg[\maxDensityHz] ?? { 12.0 }),
					"slewMs" -> (sCfg[\slewMs] ?? { 500.0 }),
					"history" -> (sCfg[\history] ?? { 7 }),
					"ctrlWindowSize" -> (if (lCtrl.notNil) { lCtrl[\windowSize] } { 15 }),
					"phraseThreshDb" -> (sCfg[\phraseThreshDb] ?? { -45.0 }),
					"phraseHoldSec" -> (sCfg[\phraseHoldSec] ?? { 0.6 })
				],
				"descriptors" -> cal
			];
			self[\uiAddr].sendMsg('/ui/cond/state', cId, ~adJsonStringify.value(payload, 0));
		};

		~pushSnapshot = { |self|
			var jsonStr = ~adJsonStringify.value(self.buildSnapshotDict, 0);
			self[\uiAddr].sendMsg('/ui/state/snapshot', jsonStr);
		};

		~pushCueDetail = { |self, cueIdx|
			var sum = self[\cuelist].buildCueSummary(cueIdx);
			if (sum.notNil) {
				self[\uiAddr].sendMsg('/ui/cue/detail', cueIdx.asInteger, ~adJsonStringify.value(sum, 0));
			};
		};

		~pushMachineInfo = { |self|
			if (self[\machineConfig].notNil) {
				var rep = self[\machineConfig].buildHardwareReport;
				var jsonStr = ~adJsonStringify.value(rep, 0);
				self[\uiAddr].sendMsg('/ui/machine/info', jsonStr);
			};
		};

		~reattachPipe = { |self, newPipe|
			var prevOnsetCb;
			self[\testSourceActive] = Array.fill(self[\dsp][\numChannels], false);
			self[\pipe] = newPipe;
			prevOnsetCb = newPipe[\listeners][\onset];
			newPipe.on(\onset, { |ch, evt, speedSt|
				if (prevOnsetCb.notNil) { prevOnsetCb.value(ch, evt, speedSt) };
				self[\uiAddr].sendMsg('/ui/telem/onset',
					ch.asInteger,
					evt[\onsetMode].asInteger,
					evt[\loudnessDb].asFloat,
					evt[\grainerEnv].asFloat
				);
			});
		};

		~notify = { |self, level, message|
			self[\uiAddr].sendMsg('/ui/notify', level.asString, message.asString);
		};

		~pushOverview = { |self|
			var numCh = self[\dsp][\numChannels];
			var payload = List.new(1 + (numCh * 3));
			var hwLv = self[\dsp][\hwLevelsDb];
			payload.add((self[\server].avgCPU ?? { 0.0 }).asFloat);
			numCh.do { |i|
				var chInfo = self[\dsp].getChannel(i + 1);
				var isActive = chInfo.notNil and: { chInfo[\active] === true };
				var st = if (isActive) { self[\pipe].getChannelState(i + 1) } { nil };
				var loud = if (st.notNil) { st[\loud] } { nil };
				if (loud.notNil) {
					payload.add(loud[\rmsDb][\raw].asFloat);
					payload.add(loud[\loudnessDb][\value].asFloat);
					payload.add((loud[\gateOpen] ?? { 0.0 }).asFloat);
				} {
					payload.add(-120.0);
					payload.add(0.0);
					payload.add(0.0);
				};
			};
			self[\uiAddr].sendMsg('/ui/telem/overview', *payload.asArray);
			if (hwLv.notNil and: { hwLv.size > 0 }) {
				self[\uiAddr].sendMsg('/ui/telem/hw_levels', *(hwLv.collect { |v| v.asFloat.round(0.1) }));
			};
		};

		~pushFocus = { |self|
			var ch = self[\focusCh];
			var st = self[\pipe].getChannelState(ch);
			if (st.notNil) {
				var loud = st[\loud];
				var pitch = st[\pitch];
				var spec = st[\spectral];
				var spd = st[\speed];
				var ctrls = st[\controllers];
				var loudC = if (ctrls.notNil) { ctrls[\loudness] } { nil };
				var centC = if (ctrls.notNil) { ctrls[\centroid] } { nil };

				self[\uiAddr].sendMsg('/ui/telem/focus',
					ch.asInteger,
					if (loud.notNil) { loud[\loudnessDb][\raw].asFloat } { -120.0 },
					if (loud.notNil) { loud[\loudnessDb][\value].asFloat } { 0.0 },
					if (loud.notNil) { loud[\grainerEnv][\raw].asFloat } { 0.0 },
					if (pitch.notNil) { pitch[\pitchMidi][\filtered].asFloat } { 0.0 },
					if (pitch.notNil) { pitch[\pitchMidi][\value].asFloat } { 0.0 },
					if (pitch.notNil) { pitch[\pitchConf][\raw].asFloat } { 0.0 },
					if (pitch.notNil and: { pitch[\pitchHeld] === true }) { 1 } { 0 },
					if (spec.notNil) { spec[\centroid][\raw].asFloat } { 0.0 },
					if (spec.notNil) { spec[\centroid][\value].asFloat } { 0.0 },
					if (spec.notNil) { spec[\flatness][\raw].asFloat } { -100.0 },
					if (spec.notNil) { spec[\flatness][\value].asFloat } { 0.0 },
					if (spec.notNil) { spec[\novelty][\value].asFloat } { 0.0 },
					if (spd.notNil) { spd[\speed].asFloat } { 0.0 },
					if (spd.notNil) { spd[\onsetDensity].asFloat } { 0.0 },
					if (spd.notNil) { spd[\tempoBpm].asFloat } { 0.0 },
					if (loudC.notNil) { loudC[\mean].asFloat } { 0.0 },
					if (loudC.notNil) { loudC[\slope].asFloat } { 0.5 },
					if (centC.notNil) { centC[\mean].asFloat } { 0.0 },
					if (centC.notNil) { centC[\slope].asFloat } { 0.5 }
				);
			};
		};

		// Push 13 MFCC + 16 MelBands vectors ONLY when mfccMel analysis is enabled on focusCh
		~pushFocusMfcc = { |self|
			var ch = self[\focusCh];
			var chInfo = self[\dsp].getChannel(ch);
			if (chInfo.notNil and: { chInfo[\analyses][\mfccMel] === true }) {
				var st = self[\pipe].getChannelState(ch);
				if (st.notNil and: { st[\mfcc].notNil or: { st[\mel].notNil } }) {
					var mfcc = st[\mfcc] ?? { Array.fill(13, 0.0) };
					var mel = st[\mel] ?? { Array.fill(16, 0.0) };
					var payload = [ch.asInteger] ++ mfcc.collect(_.asFloat) ++ mel.collect(_.asFloat);
					self[\uiAddr].sendMsg('/ui/telem/mfcc', *payload);
				};
			};
		};

		// Push high-level musical & ensemble meta-descriptors for focusCh (15 Hz when meta enabled)
		~pushFocusMeta = { |self|
			var ch = self[\focusCh];
			var chInfo = self[\dsp].getChannel(ch);
			if (chInfo.notNil and: { chInfo[\analyses][\meta] !== false }) {
				var st = self[\pipe].getChannelState(ch);
				if (st.notNil) {
					var ms = st[\musical] ?? { self[\meta].getMusicalState(ch) };
					var es = st[\ensemble] ?? { self[\meta].getEnsembleState };
					if (ms.notNil and: { es.notNil }) {
						self[\uiAddr].sendMsg('/ui/telem/meta',
							ch.asInteger,
							ms[\musicalEnergy].asFloat,
							ms[\phraseActive].asInteger,
							ms[\phraseDurationSec].asFloat,
							ms[\silenceDurationSec].asFloat,
							ms[\dutyCycle].asFloat,
							ms[\rhythmicRegularity].asFloat,
							ms[\melodicContour].asFloat,
							ms[\pitchRangeSemitones].asFloat,
							ms[\pitchStability].asFloat,
							ms[\tonality].asFloat,
							ms[\timbreFlux].asFloat,
							es[\ensembleVoicesCount].asInteger,
							es[\ensembleActiveStrips].asInteger,
							es[\ensembleEnergy].asFloat,
							es[\ensembleDensity].asFloat
						);
					};
				};
			};
		};

		// Push ML Classifier summary (classes, counts, trained, config) for channel ch
		~pushMlState = { |self, ch = nil|
			var ml = self[\pipe][\ml];
			if (ml.notNil) {
				var cId = (ch ?? { self[\focusCh] }).asInteger.clip(1, self[\dsp][\numChannels]);
				var summary = ml.getUiSummary(cId);
				self[\uiAddr].sendMsg('/ui/ml/state', cId, ~adJsonStringify.value(summary, 0));
			};
		};

		// Push live ML classification telemetry (15 Hz when ML is enabled on focusCh)
		~pushFocusMl = { |self|
			var ml = self[\pipe][\ml];
			if (ml.notNil) {
				var ch = self[\focusCh];
				var chInfo = self[\dsp].getChannel(ch);
				if (chInfo.notNil and: { chInfo[\analyses][\ml] === true }) {
					var st = ml.getState(ch);
					if (st.notNil) {
						self[\uiAddr].sendMsg('/ui/telem/ml',
							ch.asInteger,
							if (st[\trained] === true) { 1 } { 0 },
							(st[\classIdx] ?? { -1 }).asInteger,
							(st[\className] ?? { "" }).asString,
							(st[\conf] ?? { 0.0 }).asFloat,
							(st[\prob0] ?? { 0.0 }).asFloat,
							(st[\prob1] ?? { 0.0 }).asFloat,
							(st[\prob2] ?? { 0.0 }).asFloat,
							(st[\prob3] ?? { 0.0 }).asFloat,
							(st[\prob4] ?? { 0.0 }).asFloat,
							(st[\prob5] ?? { 0.0 }).asFloat
						);
					};
				};
			};
		};

		~start = { |self|
			var port = self[\recvPort];
			var mutatingCueCmds = IdentitySet[
				'/ui/cmd/gate', '/ui/cmd/route/range', '/ui/cmd/target/enable',
				'/ui/cmd/target/upsert', '/ui/cmd/target/delete', '/ui/cmd/route/upsert', '/ui/cmd/route/delete',
				'/ui/cmd/dsp/channel', '/ui/cmd/dsp/block', '/ui/cmd/dsp/param',
				'/ui/cmd/channel/hwbus', '/ui/cmd/channels/patch_1to16', '/ui/cmd/channel/analysis', '/ui/cmd/channel/preset', '/ui/cmd/channel/name',
				'/ui/cmd/cond/set', '/ui/cmd/meta/set', '/ui/cmd/learn/stop', '/ui/cmd/learn/reset',
				'/ui/cmd/ml/train', '/ui/cmd/ml/config', '/ui/cmd/ml/reset'
			];
			var mutatingFileOnlyCmds = IdentitySet[
				'/ui/cmd/cue/add', '/ui/cmd/cue/edit', '/ui/cmd/cue/move',
				'/ui/cmd/cue/duplicate', '/ui/cmd/cue/delete', '/ui/cmd/cue/capture_full',
				'/ui/cmd/cue/update_gates', '/ui/cmd/cue/import_from_file'
			];
			var addCmd = { |path, handler|
				self[\oscFuncs].add(OSCFunc({ |msg|
					try {
						if (mutatingCueCmds.includes(path)) {
							self[\dirtyCue] = true;
							self[\dirtyFile] = true;
						};
						if (mutatingFileOnlyCmds.includes(path)) {
							self[\dirtyFile] = true;
							if ((path == '/ui/cmd/cue/capture_full') or: { path == '/ui/cmd/cue/add' }) {
								self[\dirtyCue] = false;
							};
						};
						handler.value(msg);
					} { |err|
						("ERROR [ui_server] " ++ path ++ ": " ++ err.errorString).postln;
						self.notify("error", path.asString ++ ": " ++ err.errorString);
					};
				}, path, recvPort: port));
			};

			self.stopServer;

			// --- Register all /ui/cmd/* handlers ---
			addCmd.value('/ui/cmd/sync', { |msg|
				self.pushSnapshot;
				self.pushMachineInfo;
				self.pushCuelistFiles;
				self.pushAudioSamples;
				self.pushCondState(self[\focusCh]);
				self.pushMlState(self[\focusCh]);
			});

			addCmd.value('/ui/cmd/test/files', { |msg|
				self.pushAudioSamples;
			});

			addCmd.value('/ui/cmd/cuelist/list', { |msg|
				self.pushCuelistFiles;
			});

			addCmd.value('/ui/cmd/cuelist/clear', { |msg|
				self[\cuelist].clearCuelist("Nouveau Projet");
				self[\currentFilePath] = nil;
				self[\dirtyCue] = false;
				self[\dirtyFile] = false;
				self.notify("info", "Cuelist vidée");
				self.pushSnapshot;
			});

			addCmd.value('/ui/cmd/focus', { |msg|
				if (msg.size >= 2) {
					self[\focusCh] = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					self.pushSnapshot;
					self.pushCondState(self[\focusCh]);
					self.pushMlState(self[\focusCh]);
				};
			});

			addCmd.value('/ui/cmd/cue/go', { |msg|
				if (msg.size >= 2) {
					var target = msg[1];
					var fade = if ((msg.size >= 3) and: { msg[2].asFloat >= 0.0 }) { msg[2].asFloat } { nil };
					self[\cuelist].go(target, fade);
				};
			});

			addCmd.value('/ui/cmd/cue/next', { |msg|
				var fade = if ((msg.size >= 2) and: { msg[1].asFloat >= 0.0 }) { msg[1].asFloat } { nil };
				self[\cuelist].nextCue(fade);
			});

			addCmd.value('/ui/cmd/cue/prev', { |msg|
				var fade = if ((msg.size >= 2) and: { msg[1].asFloat >= 0.0 }) { msg[1].asFloat } { nil };
				self[\cuelist].prevCue(fade);
			});

			addCmd.value('/ui/cmd/cue/stop', { |msg|
				self[\cuelist].stopSequencer;
				self.notify("info", "Sequencer timers & audio triggers stopped");
				self.pushSnapshot;
			});

			addCmd.value('/ui/cmd/cuelist/save', { |msg|
				var rawArg = if ((msg.size >= 2) and: { msg[1].asString.notEmpty }) {
					msg[1].asString
				} {
					self[\currentFilePath]
				};
				if (rawArg.notNil and: { rawArg.notEmpty }) {
					var path = if (rawArg.beginsWith("/")) {
						rawArg
					} {
						var fn = if (rawArg.endsWith(".json")) { rawArg } { rawArg ++ ".json" };
						self[\cuesDir] +/+ fn
					};
					if (File.exists(self[\cuesDir]).not) { File.mkdir(self[\cuesDir]) };
					self[\cuelist].saveFile(path);
					self[\currentFilePath] = path;
					self[\dirtyFile] = false;
					self.notify("ok", "Cuelist sauvegardée : " ++ path.basename);
					self.pushCuelistFiles;
					self.pushSnapshot;
				} {
					self.notify("warn", "Indiquez un nom de fichier (Enregistrer sous)");
				};
			});

			addCmd.value('/ui/cmd/cuelist/load', { |msg|
				if (msg.size >= 2) {
					var rawArg = msg[1].asString;
					var path = if (rawArg.beginsWith("/")) { rawArg } { self[\cuesDir] +/+ rawArg };
					if (File.exists(path)) {
						self[\cuelist].loadFile(path);
						if (self[\machineConfig].notNil) {
							self[\machineConfig].applyNetworkOverrides(self[\router]);
						};
						self[\currentFilePath] = path;
						if (self[\cuelist][\cues].notEmpty) { self[\cuelist].go(0) };
						self[\dirtyCue] = false;
						self[\dirtyFile] = false;
						self.notify("ok", "Cuelist chargée : " ++ path.basename);
						self.pushSnapshot;
						self.pushCondState(self[\focusCh]);
						self.pushMlState(self[\focusCh]);
					} {
						self.notify("error", "Fichier introuvable : " ++ path);
					};
				};
			});

			addCmd.value('/ui/cmd/cuelist/trash', { |msg|
				if (msg.size >= 2) {
					var fname = PathName(msg[1].asString).fileName;
					if (fname.notEmpty and: { fname.endsWith(".json") } and: { fname.contains("..").not }) {
						var fullPath = self[\cuesDir] +/+ fname;
						if (File.exists(fullPath)) {
							var res = self.moveFileToTrash(fullPath);
							if (res.beginsWith("OK:")) {
								if (self[\currentFilePath].notNil and: { PathName(self[\currentFilePath]).fileName == fname }) {
									self[\currentFilePath] = nil;
									self[\dirtyFile] = true;
								};
								self.notify("info", "Déplacée vers la corbeille : " ++ fname);
								self.pushCuelistFiles;
								self.pushSnapshot;
							} {
								self.notify("error", "Impossible de mettre à la corbeille : " ++ res);
							};
						} {
							self.notify("error", "Fichier introuvable : " ++ fname);
						};
					} {
						self.notify("error", "Nom de fichier invalide : " ++ fname);
					};
				};
			});

			addCmd.value('/ui/cmd/gate', { |msg|
				if (msg.size >= 3) {
					self[\router].setGate(msg[1].asString, msg[2].asFloat > 0.5);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/route/range', { |msg|
				if (msg.size >= 4) {
					self[\router].setRouteRange(msg[1].asString, msg[2].asFloat, msg[3].asFloat);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/target/enable', { |msg|
				if (msg.size >= 3) {
					self[\router].setTargetEnabled(msg[1].asString, msg[2].asFloat > 0.5);
					self.pushSnapshot;
				};
			});

			// --- Dynamic OSC Routes, Targets & Cues CRUD ---
			addCmd.value('/ui/cmd/route/upsert', { |msg|
				if (msg.size >= 2) {
					var rDict = ~adJsonParse.value(msg[1].asString);
					var r = self[\router].setRoute(rDict);
					self.notify("ok", "Route OSC enregistrée : " ++ r[\address]);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/route/delete', { |msg|
				if (msg.size >= 2) {
					var rid = msg[1].asString;
					self[\router].removeRoute(rid);
					self.notify("info", "Route supprimée : " ++ rid);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/target/upsert', { |msg|
				if (msg.size >= 2) {
					var tDict = ~adJsonParse.value(msg[1].asString);
					var tid = (tDict["id"] ?? { "target_" ++ (self[\router][\targets].size + 1) }).asString;
					self[\router].setTarget(
						tid,
						tDict["host"] ?? { "127.0.0.1" },
						tDict["port"] ?? { 9000 },
						tDict["maxRateHz"] ?? { 60.0 },
						tDict["defaultDeadband"] ?? { 0.002 },
						tDict["enabled"] ?? { true },
						tDict["appPreset"] ?? { "custom" }
					);
					if (self[\machineConfig].notNil) {
						self[\machineConfig].applyNetworkOverrides(self[\router]);
					};
					self.notify("ok", "Destination OSC mise à jour : " ++ tid);
					self.pushSnapshot;
					self.pushMachineInfo;
				};
			});

			addCmd.value('/ui/cmd/target/delete', { |msg|
				if (msg.size >= 2) {
					var tid = msg[1].asString;
					self[\router].removeTarget(tid);
					self.notify("info", "Destination supprimée : " ++ tid);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/cue/add', { |msg|
				if (msg.size >= 2) {
					var cDict = ~adJsonParse.value(msg[1].asString);
					var fullCue = self[\cuelist].buildFullCueSnapshot(cDict);
					var idx = self[\cuelist].addCue(fullCue);
					self[\cuelist].go(idx, 0.0);
					self.notify("ok", "Cue créée (état complet mémorisé) : " ++ self[\cuelist][\cues][idx]["name"]);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/cue/capture_full', { |msg|
				var target = if (msg.size >= 2) { msg[1] } { self[\cuelist][\currentCueIndex] };
				if (target.notNil and: { self[\cuelist].captureFullStateToCue(target) }) {
					self.notify("ok", "État complet (analyses, paramètres & gates) mémorisé dans la Cue");
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/cue/update_gates', { |msg|
				var target = if (msg.size >= 2) { msg[1] } { self[\cuelist][\currentCueIndex] };
				if (target.notNil and: { self[\cuelist].updateCueGatesFromRouter(target) }) {
					self.notify("ok", "Gates OSC mémorisés dans la Cue active");
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/channel/hwbus', { |msg|
				if (msg.size >= 3) {
					self[\dsp].setHwBus(msg[1].asInteger, msg[2].asInteger);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/channels/patch_1to16', { |msg|
				var n = self[\dsp][\numChannels];
				n.do { |i|
					self[\dsp].setHwBus(i + 1, i + 1);
				};
				self.notify("ok", "Patch 1:1 appliqué (Tranches 1.." ++ n ++ " ← In 1.." ++ n ++ ")");
				self.pushSnapshot;
			});

			addCmd.value('/ui/cmd/channel/analysis', { |msg|
				if (msg.size >= 4) {
					self[\dsp].setAnalysisEnabled(msg[1].asInteger, msg[2].asSymbol, msg[3].asFloat > 0.5);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/channel/preset', { |msg|
				if (msg.size >= 3) {
					self.applyStripPreset(msg[1].asInteger, msg[2].asString);
				};
			});

			addCmd.value('/ui/cmd/cue/delete', { |msg|
				if (msg.size >= 2) {
					var idOrIdx = msg[1];
					if (self[\cuelist].removeCue(idOrIdx)) {
						self.notify("info", "Cue supprimée");
						self.pushSnapshot;
					};
				};
			});

			addCmd.value('/ui/cmd/cue/inspect', { |msg|
				if (msg.size >= 2) {
					self.pushCueDetail(msg[1].asInteger);
				};
			});

			addCmd.value('/ui/cmd/cue/import_from_file', { |msg|
				if (msg.size >= 3) {
					var srcFile = PathName(msg[1].asString).fileName; // sanitize to basename inside cuesDir
					var srcIdx = msg[2].asInteger;
					var destIdx = if (msg.size >= 4) { msg[3].asInteger } { -1 };
					var mode = if (msg.size >= 5) { msg[4].asString } { "insert" };
					var mergeDeps = if (msg.size >= 6) { msg[5].asFloat > 0.5 } { true };
					var fullPath = self[\cuesDir] +/+ srcFile;
					var res = self[\cuelist].importCueFromFile(fullPath, srcIdx, destIdx, mode, mergeDeps);
					if (self[\machineConfig].notNil and: { res["mergedTargets"] > 0 }) {
						self[\machineConfig].applyNetworkOverrides(self[\router]);
					};
					self.notify("ok",
						(if (mode == "replace") { "Cue remplacée : " } { "Cue importée : " })
						++ res["cueName"]
						++ (if ((res["mergedRoutes"] > 0) or: { res["mergedTargets"] > 0 }) {
							" (+" ++ res["mergedRoutes"] ++ " routes, +" ++ res["mergedTargets"] ++ " cibles)"
						} { "" })
					);
					self.pushSnapshot;
					self.pushCueDetail(res["destIdx"]);
				};
			});

			addCmd.value('/ui/cmd/cue/edit', { |msg|
				if (msg.size >= 3) {
					var idOrIdx = msg[1];
					var patch = ~adJsonParse.value(msg[2].asString);
					if (self[\cuelist].updateCueMetadata(idOrIdx, patch)) {
						self.notify("ok", "Cue mise à jour");
						self.pushSnapshot;
					};
				};
			});

			addCmd.value('/ui/cmd/cue/move', { |msg|
				if (msg.size >= 3) {
					if (self[\cuelist].moveCue(msg[1].asInteger, msg[2].asInteger)) {
						self.pushSnapshot;
					};
				};
			});

			addCmd.value('/ui/cmd/cue/duplicate', { |msg|
				if (msg.size >= 2) {
					var newIdx = self[\cuelist].duplicateCue(msg[1]);
					if (newIdx.notNil) {
						self.notify("ok", "Cue dupliquée");
						self.pushSnapshot;
					};
				};
			});

			// --- Per-Descriptor Conditioning Controls ---
			addCmd.value('/ui/cmd/cond/get', { |msg|
				var ch = if (msg.size >= 2) { msg[1].asInteger } { self[\focusCh] };
				self.pushCondState(ch);
			});

			addCmd.value('/ui/cmd/cond/set', { |msg|
				if (msg.size >= 4) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var descKey = msg[2].asString;
					var patch = ~adJsonParse.value(msg[3].asString);
					if (descKey == "_channel") {
						var clean = IdentityDictionary.new;
						patch.keysValuesDo { |k, v| clean[k.asSymbol] = v };
						self[\cond].setChannelConfig(ch, clean);
					} {
						var clean = IdentityDictionary.new;
						patch.keysValuesDo { |k, v|
							clean[k.asSymbol] = if (k.asSymbol == \curve) { v.asSymbol } { v };
						};
						self[\cond].setDescConfig(ch, descKey.asSymbol, clean);
					};
					self.pushCondState(ch);
				};
			});

			// --- Meta-Descriptors Configuration (speed window, slew, tempo history, trend window) ---
			addCmd.value('/ui/cmd/meta/set', { |msg|
				if (msg.size >= 3) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var patch = ~adJsonParse.value(msg[2].asString);
					if (patch.isKindOf(Dictionary)) {
						var sPatch = IdentityDictionary.new;
						["densityWindowSec", "maxDensityHz", "slewMs", "history", "phraseThreshDb", "phraseHoldSec"].do { |k|
							if (patch.includesKey(k)) { sPatch[k.asSymbol] = patch[k].asFloat };
						};
						if (sPatch.notEmpty) { self[\meta].setSpeedConfig(ch, sPatch) };
						if (patch.includesKey("ctrlWindowSize")) {
							var ws = patch["ctrlWindowSize"].asInteger.clip(3, 200);
							self[\meta].trackController(ch, \loudness, ws);
							self[\meta].trackController(ch, \centroid, ws);
						};
						self.pushCondState(ch);
					};
				};
			});

			// --- Small-Data ML Timbre & Technique Classifier (/ui/cmd/ml/*) ---
			addCmd.value('/ui/cmd/ml/get', { |msg|
				var ch = if (msg.size >= 2) { msg[1].asInteger } { self[\focusCh] };
				self.pushMlState(ch);
			});

			addCmd.value('/ui/cmd/ml/add_class', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 2 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var nm = if ((msg.size >= 3) and: { msg[2].asString.notEmpty }) { msg[2].asString } { nil };
					ml.addClass(ch, nm);
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/rename', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 4 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					ml.renameClass(ch, msg[2].asInteger, msg[3].asString);
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/remove_class', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 3 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					ml.removeClass(ch, msg[2].asInteger);
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/clear_class', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 3 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					ml.clearClassSamples(ch, msg[2].asInteger);
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/rec', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 3 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var cIdx = msg[2].asInteger;
					if (cIdx >= 0) {
						// Ensure strip, ML, MFCC & Spectral blocks are active so frames flow immediately
						self[\dsp].setChannelActive(ch, true);
						self[\dsp].setAnalysisEnabled(ch, \ml, true);
						ml.setRecording(ch, cIdx);
						self.pushSnapshot;
					} {
						ml.setRecording(ch, nil);
					};
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/train', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 2 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var res = ml.train(ch);
					if (res[\ok] === true) {
						self[\dsp].setAnalysisEnabled(ch, \ml, true);
						self.notify("ok", "ML trained (Ch " ++ ch ++ "): " ++ res[\numClasses] ++ " classes, " ++ res[\totalSamples] ++ " frames");
						self.pushSnapshot;
					} {
						self.notify("warn", "ML: " ++ (res[\reason] ?? { "need >= 2 classes with >= 3 samples" }));
					};
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/config', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 3 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var patch = ~adJsonParse.value(msg[2].asString);
					ml.setConfig(ch, patch);
					self.pushMlState(ch);
				};
			});

			addCmd.value('/ui/cmd/ml/reset', { |msg|
				var ml = self[\pipe][\ml];
				if (ml.notNil and: { msg.size >= 2 }) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					ml.resetChannel(ch);
					self.notify("info", "ML classifier reset (Ch " ++ ch ++ ")");
					self.pushMlState(ch);
				};
			});

			// --- Live OSC Ping Test (verifies target reachability & Live OSC Monitor) ---
			addCmd.value('/ui/cmd/osc/ping', { |msg|
				var tid = if ((msg.size >= 2) and: { msg[1].asString.notEmpty }) {
					msg[1].asString
				} {
					var enabledIds = self[\router][\targets].keys.asArray.sort.select { |k|
						self[\router][\targets][k][\enabled]
					};
					if (enabledIds.notEmpty) { enabledIds[0] } { nil }
				};
				if (tid.notNil and: { self[\router].sendOneShot(tid, "/ad/ping", [1], \test) }) {
					self.notify("ok", "Ping OSC envoyé -> " ++ tid ++ " (/ad/ping 1)");
					self.pushUdpThroughput;
				} {
					self.notify("warn", "Aucune destination OSC active pour envoyer le Ping");
				};
			});

			// --- Clean System Shutdown from GUI ---
			addCmd.value('/ui/cmd/system/shutdown', { |msg|
				"[ui_server] Shutdown requested from GUI.".postln;
				self.notify("info", "Arrêt propre du moteur SuperCollider...");
				if (self[\shutdownFunc].notNil) {
					self[\shutdownFunc].value;
				} {
					SystemClock.sched(0.3, {
						self.cleanup;
						if (self[\server].serverRunning) { self[\server].quit };
						SystemClock.sched(0.3, { 0.exit; nil });
						nil
					});
				};
			});

			addCmd.value('/ui/cmd/dsp/channel', { |msg|
				if (msg.size >= 3) {
					self[\dsp].setChannelActive(msg[1].asInteger, msg[2].asFloat > 0.5);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/dsp/block', { |msg|
				if (msg.size >= 4) {
					self[\dsp].setBlockActive(msg[1].asInteger, msg[2].asSymbol, msg[3].asFloat > 0.5);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/dsp/param', { |msg|
				if (msg.size >= 4) {
					var ch = msg[1].asInteger;
					var pName = msg[2].asSymbol;
					var val = msg[3].asFloat;
					self[\dsp].setParam(ch, pName, val);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/channel/name', { |msg|
				if (msg.size >= 3) {
					self[\dsp].setChannelName(msg[1].asInteger, msg[2].asString);
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/learn/start', { |msg|
				if (msg.size >= 2) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					self[\cond].startLearn(ch);
					self[\learnActive][ch - 1] = true;
					self.notify("info", "Learn started on Ch " ++ ch ++ " (collecting p05/p95)");
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/learn/stop', { |msg|
				if (msg.size >= 2) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var apply = if (msg.size >= 3) { msg[2].asFloat > 0.5 } { true };
					var rep = self[\cond].stopLearn(ch, apply);
					self[\learnActive][ch - 1] = false;
					self.notify("ok", "Learn stopped on Ch " ++ ch ++ " (" ++ rep.size ++ " descriptors calibrated)");
					self.pushSnapshot;
					self.pushCondState(ch);
				};
			});

			addCmd.value('/ui/cmd/learn/reset', { |msg|
				if (msg.size >= 2) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					self[\cond].resetCalibration(ch);
					self[\learnActive][ch - 1] = false;
					self.notify("info", "Calibration reset on Ch " ++ ch);
					self.pushSnapshot;
					self.pushCondState(ch);
				};
			});

			addCmd.value('/ui/cmd/test/source', { |msg|
				if (msg.size >= 3) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var enable = msg[2].asFloat > 0.5;
					var mode = if (msg.size >= 4) { msg[3].asInteger } { 0 };
					var freq = if (msg.size >= 5) { msg[4].asFloat } { 440.0 };
					var rate = if (msg.size >= 6) { msg[5].asFloat } { 2.5 };
					if (enable) {
						self[\dsp].setChannelActive(ch, true);
						self[\dsp].startTestSource(ch, mode, freq, rate, 0.5);
						self[\testSourceActive][ch - 1] = true;
						self[\testSourceSel][ch - 1] = mode.asString;
						self.notify("info", "Test signal ON (Ch " ++ ch ++ ", mode " ++ mode ++ ")");
					} {
						self[\dsp].stopTestSource(ch);
						self[\dsp].setInputSource(ch, \hardware);
						self[\testSourceActive][ch - 1] = false;
						self.notify("info", "Test signal OFF (Ch " ++ ch ++ " -> hardware input)");
					};
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/test/file', { |msg|
				if (msg.size >= 4) {
					var ch = msg[1].asInteger.clip(1, self[\dsp][\numChannels]);
					var enable = msg[2].asFloat > 0.5;
					var rawName = msg[3].asString;
					var fullPath = if (rawName.beginsWith("/")) { rawName } { self[\samplesDir] +/+ rawName };
					if (enable) {
						self[\dsp].setChannelActive(ch, true);
						if (self[\dsp].startFileSource(ch, fullPath, 0.85, 1.0)) {
							self[\testSourceActive][ch - 1] = true;
							self[\testSourceSel][ch - 1] = "file:" ++ PathName(rawName).fileName;
							self.notify("ok", "Audio file ON (Ch " ++ ch ++ "): " ++ PathName(rawName).fileName);
						} {
							self.notify("error", "File not found: " ++ rawName);
						};
					} {
						self[\dsp].stopTestSource(ch);
						self[\dsp].setInputSource(ch, \hardware);
						self[\testSourceActive][ch - 1] = false;
						self.notify("info", "Test signal OFF (Ch " ++ ch ++ " -> hardware input)");
					};
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/test/stop_all', { |msg|
				self[\dsp][\numChannels].do { |i|
					var ch = i + 1;
					if (self[\testSourceActive][i] === true) {
						self[\dsp].stopTestSource(ch);
						self[\dsp].setInputSource(ch, \hardware);
						self[\testSourceActive][i] = false;
					};
				};
				self.notify("info", "All test sources stopped -> hardware inputs active");
				self.pushSnapshot;
			});

			addCmd.value('/ui/cmd/osc/mute', { |msg|
				var mute = if (msg.size >= 2) { msg[1].asFloat > 0.5 } { (self[\router][\globalMute] === true).not };
				self[\router].setGlobalMute(mute);
				self.notify(if (mute) { "warn" } { "ok" }, if (mute) { "OSC Output MUTED (all targets paused)" } { "OSC Output ACTIVE" });
				self.pushSnapshot;
			});

			addCmd.value('/ui/cmd/midi/scan', { |msg|
				var sources = self[\cuelist].listMidiSources;
				self[\cuelist].enableMidiControl(true);
				self[\uiAddr].sendMsg('/ui/midi/sources', ~adJsonStringify.value(sources, 0));
			});

			addCmd.value('/ui/cmd/midi/learn', { |msg|
				var idx = if (msg.size >= 2) { msg[1].asInteger } { -1 };
				if (idx < 0) {
					self[\cuelist].stopMidiLearn;
					self.notify("info", "MIDI Learn cancelled");
					self.pushSnapshot;
				} {
					if (self[\cuelist].startMidiLearn(idx, { |cueIdx, trig|
						self[\dirtyFile] = true;
						self[\uiAddr].sendMsg('/ui/midi/learned', cueIdx.asInteger, ~adJsonStringify.value(trig, 0));
						self.notify("ok", "MIDI Trigger learned for Cue #" ++ (cueIdx + 1));
						self.pushSnapshot;
					})) {
						self.notify("info", "MIDI Learn armed — press a MIDI note, pedal CC, or Program Change...");
						self.pushSnapshot;
					};
				};
			});

			addCmd.value('/ui/cmd/midi/learn_transport', { |msg|
				var act = if (msg.size >= 2) { msg[1].asString } { "" };
				if (act.isEmpty) {
					self[\cuelist].stopMidiLearn;
					self.notify("info", "MIDI Learn cancelled");
					self.pushSnapshot;
				} {
					if (self[\cuelist].startMidiTransportLearn(act, { |actionStr, trig|
						if (self[\machineConfig].notNil) {
							self[\machineConfig].updateMidi(Dictionary[
								"inputDevice" -> (self[\cuelist][\midiDeviceFilter] ?? { "" }),
								"transport" -> self[\cuelist][\midiTransport]
							]);
						};
						self.notify("ok", "MIDI Transport saved to machine config (" ++ actionStr ++ ")");
						self.pushSnapshot;
					})) {
						self.notify("info", "MIDI Learn armed for " ++ act ++ " — press a MIDI key, pad, or pedal...");
						self.pushSnapshot;
					};
				};
			});

			addCmd.value('/ui/cmd/midi/set_transport', { |msg|
				if (msg.size >= 2) {
					var act = msg[1].asString;
					var rawJson = if (msg.size >= 3) { msg[2].asString } { "" };
					if (rawJson.isEmpty) {
						self[\cuelist].setMidiTransport(act, nil);
					} {
						self[\cuelist].setMidiTransport(act, ~adJsonParse.value(rawJson));
					};
					if (self[\machineConfig].notNil) {
						self[\machineConfig].updateMidi(Dictionary[
							"inputDevice" -> (self[\cuelist][\midiDeviceFilter] ?? { "" }),
							"transport" -> self[\cuelist][\midiTransport]
						]);
					};
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/midi/set_transport_mode', { |msg|
				if (msg.size >= 3) {
					var act = msg[1].asString;
					var mode = msg[2].asString;
					self[\cuelist].setMidiTransportMode(act, mode);
					if (self[\machineConfig].notNil) {
						self[\machineConfig].updateMidi(Dictionary[
							"inputDevice" -> (self[\cuelist][\midiDeviceFilter] ?? { "" }),
							"transport" -> self[\cuelist][\midiTransport]
						]);
					};
					self.pushSnapshot;
				};
			});

			addCmd.value('/ui/cmd/midi/clear_all_transport', { |msg|
				self[\cuelist].clearAllMidiTransport;
				if (self[\machineConfig].notNil) {
					self[\machineConfig].updateMidi(Dictionary[
						"inputDevice" -> (self[\cuelist][\midiDeviceFilter] ?? { "" }),
						"transport" -> self[\cuelist][\midiTransport]
					]);
				};
				self.notify("info", "All MIDI transport bindings cleared");
				self.pushSnapshot;
			});

			addCmd.value('/ui/cmd/midi/set_device', { |msg|
				var dev = if (msg.size >= 2) { msg[1].asString } { "" };
				self[\cuelist].setMidiDeviceFilter(dev);
				self[\cuelist].enableMidiControl(true);
				if (self[\machineConfig].notNil) {
					self[\machineConfig].updateMidi(Dictionary[
						"inputDevice" -> dev,
						"transport" -> self[\cuelist][\midiTransport]
					]);
				};
				self.notify("ok", "MIDI input filter saved: " ++ if (dev.isEmpty) { "All devices" } { dev });
				self.pushSnapshot;
			});

			// --- Machine-local Hardware & Network Setup (saved in config/machine.json, never in Cues) ---
			addCmd.value('/ui/cmd/machine/scan', { |msg|
				self.pushMachineInfo;
			});

			addCmd.value('/ui/cmd/machine/apply_audio', { |msg|
				if ((msg.size >= 2) and: { self[\machineConfig].notNil }) {
					var prevAudio = self[\machineConfig][\data]["audio"].copy;
					var audioDict = ~adJsonParse.value(msg[1].asString);
					self[\machineConfig].updateAudio(audioDict);
					if (self[\rebootAudioFunc].notNil) {
						self[\rebootAudioFunc].value(prevAudio);
					} {
						self.notify("ok", "Configuration audio sauvegardée (redémarrage requis)");
						self.pushMachineInfo;
					};
				};
			});

			addCmd.value('/ui/cmd/machine/apply_network', { |msg|
				if ((msg.size >= 2) and: { self[\machineConfig].notNil }) {
					var netDict = ~adJsonParse.value(msg[1].asString);
					var newCtrlPort;
					self[\machineConfig].updateNetwork(netDict);
					self[\machineConfig].applyNetworkOverrides(self[\router]);
					newCtrlPort = self[\machineConfig][\data]["network"]["oscControlPort"];
					if (newCtrlPort.notNil) {
						self[\cuelist].enableOscControl(newCtrlPort.asInteger);
					};
					self.notify("ok", "Configuration réseau OSC appliquée & sauvegardée (config/machine.json)");
					self.pushMachineInfo;
					self.pushSnapshot;
				};
			});

			// Hook Cue changes & fade progress to automatically push fresh state, conditioning & live slider interpolation
			{
				var prevCueCb = self[\cuelist][\listeners][\cueChanged];
				var prevFadeCb = self[\cuelist][\listeners][\fadeProgress];
				var lastFadeUiSync = 0.0;
				self[\cuelist].on(\cueChanged, { |idx, cue, fadeTime|
					if (prevCueCb.notNil) { prevCueCb.value(idx, cue, fadeTime) };
					self[\dirtyCue] = false;
					lastFadeUiSync = Main.elapsedTime;
					self.pushSnapshot;
					self.pushCondState(self[\focusCh]);
				});
				self[\cuelist][\externalCtrlCallback] = { |kind, detail|
					self[\uiAddr].sendMsg('/ui/telem/ext_ctrl', kind.asString, detail.asString);
					if (detail.asString.contains("mute") or: { kind.asString == "midi" }) {
						self.pushSnapshot;
					};
				};
				self[\cuelist].on(\fadeProgress, { |idx, p|
					var now = Main.elapsedTime;
					if (prevFadeCb.notNil) { prevFadeCb.value(idx, p) };
					self[\uiAddr].sendMsg('/ui/telem/fade', idx.asInteger, p.asFloat);
					// Sync UI sliders smoothly during long fades (~6 Hz) and ALWAYS at fade end (p >= 0.999)
					if ((p >= 0.999) or: { (now - lastFadeUiSync) >= 0.16 }) {
						lastFadeUiSync = now;
						self.pushSnapshot;
						self.pushCondState(self[\focusCh]);
					};
				});
			}.value;

			// Chain onto pipeline onset events to push instant onset flashes to UI
			{
				var prevOnsetCb = self[\pipe][\listeners][\onset];
				self[\pipe].on(\onset, { |ch, evt, speedSt|
					if (prevOnsetCb.notNil) { prevOnsetCb.value(ch, evt, speedSt) };
					self[\uiAddr].sendMsg('/ui/telem/onset',
						ch.asInteger,
						evt[\onsetMode].asInteger,
						evt[\loudnessDb].asFloat,
						evt[\grainerEnv].asFloat
					);
				});
			}.value;

			// Forward outgoing external OSC monitor log (per-address 10 Hz cap for RT so no route is starved; always pass priority)
			self[\router].onMonitor({ |tid, addr, args, kind|
				var now = Main.elapsedTime;
				var key = tid.asString ++ "|" ++ addr.asString;
				var lastT = self[\lastOscLogPerAddr][key] ?? { 0.0 };
				var isPrio = (kind != \rt);
				if (isPrio or: { (now - lastT) >= 0.10 }) {
					var argStr = args.collect { |a|
						if (a.isKindOf(Float)) { a.round(0.001).asString } { a.asString }
					}.join(" ");
					self[\lastOscLogPerAddr][key] = now;
					self[\uiAddr].sendMsg('/ui/osc/log', tid.asString, addr.asString, kind.asString, argStr);
				};
			});

			// Start lightweight 30 Hz telemetry loop (15 Hz overview + 30 Hz focus + 2 Hz UDP throughput)
			self[\telemRoutine] = Routine({
				var tick = 0;
				loop {
					if (self[\server].serverRunning) {
						self.pushFocus;
						if (tick.even) { self.pushOverview } { self.pushFocusMfcc; self.pushFocusMeta; self.pushFocusMl };
						if ((tick % 10) == 0) {
							var ml = self[\pipe][\ml];
							if (ml.notNil and: { ml[\channels][self[\focusCh] - 1][\recordingClassIdx].notNil }) {
								self.pushMlState(self[\focusCh]);
							};
						};
						if ((tick % 15) == 0) { self.pushUdpThroughput };
					};
					tick = tick + 1;
					(1.0 / 30.0).wait;
				};
			}).play(SystemClock);

			self[\cmdPeriodFunc] = { self.cleanup };
			CmdPeriod.add(self[\cmdPeriodFunc]);

			("[ui_server] Internal UI OSC server listening on UDP " ++ port
				++ " -> pushing telemetry to " ++ self[\uiAddr].hostname ++ ":" ++ self[\uiAddr].port).postln;
		};

		~stopServer = { |self|
			if (self[\telemRoutine].notNil) {
				self[\telemRoutine].stop;
				self[\telemRoutine] = nil;
			};
			self[\oscFuncs].do(_.free);
			self[\oscFuncs].clear;
		};

		~cleanup = { |self|
			self.stopServer;
			if (self[\cmdPeriodFunc].notNil) {
				CmdPeriod.remove(self[\cmdPeriodFunc]);
				self[\cmdPeriodFunc] = nil;
			};
		};
	};

	ui.know = true;
	ui
};
)
