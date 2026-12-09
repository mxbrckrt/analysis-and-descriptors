// analysis-and-descriptors — 16-channel DSP Manager (sclang <-> scsynth)
//
// Manages 16 independent input channels (logical indices 1..16, SC hardware buses 0..15),
// per-channel Groups and private Buses, granular DSP Bypass (.run(false) per channel
// and per heavy block: \pitch, \spectral, \mfccMel), parameter routing, internal test
// source injection, and SendReply OSC dispatch to downstream sclang stages.

(
~adCreateDspManager = { |server, numChannels = 16|
	var mgr = Environment.make;
	var paramRouting;

	server = server ?? { Server.default };

	// Map each parameter name to the Synth block that owns it
	paramRouting = IdentityDictionary[
		// ad_preproc
		\inBus -> \preproc,
		\useExtBus -> \preproc,
		\analysisGainDb -> \preproc,
		\hpfFreq -> \preproc,
		\hpfBypass -> \preproc,
		\lpfFreq -> \preproc,
		\lpfBypass -> \preproc,
		\gateThreshDb -> \preproc,
		\gateHystDb -> \preproc,
		\gateAttackMs -> \preproc,
		\gateReleaseMs -> \preproc,

		// ad_onset_loud
		\onsetMode -> \onsetLoud,
		\onsetUseGate -> \onsetLoud,
		\antibisMs -> \onsetLoud,
		\proba -> \onsetLoud,
		\grainerGain -> \onsetLoud,
		\grainerThresh -> \onsetLoud,
		\grainerHyst -> \onsetLoud,
		\slideAttackMs -> \onsetLoud,
		\slideDecayMs -> \onsetLoud,
		\ampFastUp -> \onsetLoud,
		\ampFastDown -> \onsetLoud,
		\ampSlowUp -> \onsetLoud,
		\ampSlowDown -> \onsetLoud,
		\ampOnThresh -> \onsetLoud,
		\ampOffThresh -> \onsetLoud,
		\ampFloor -> \onsetLoud,
		\ampMinSlice -> \onsetLoud,
		\ampHpf -> \onsetLoud,
		\onsetMetric -> \onsetLoud,
		\specThresh -> \onsetLoud,
		\specMinSlice -> \onsetLoud,
		\specFilterSize -> \onsetLoud,
		\specFrameDelta -> \onsetLoud,

		// ad_pitch
		\pitchAlgo -> \pitch,
		\pitchMinFreq -> \pitch,
		\pitchMaxFreq -> \pitch,

		// ad_spectral
		\specMinFreq -> \spectral,
		\specMaxFreq -> \spectral,
		\noveltyAlgo -> \spectral,

		// ad_mfcc_mel
		\mfccMinFreq -> \mfccMel,
		\mfccMaxFreq -> \mfccMel,
		\mfccStartCoeff -> \mfccMel,
		\melScale -> \mfccMel,

		// shared across multiple blocks
		\replyRate -> \allAnalyzers,
		\rtEnabled -> \allAnalyzers,
		\snapshotEnabled -> \snapshotBlocks,
		\snapshotDelayMs -> \snapshotBlocks
	];

	mgr.use {
		~server = server;
		~numChannels = numChannels;
		~initialized = false;
		~testGroup = nil;
		~channelsGroup = nil;
		~hwMeterGroup = nil;
		~numHwMeterCh = 16;
		~hwLevelsDb = Array.fill(64, -120.0);
		~channels = Array.newClear(numChannels); // 0-indexed internally, API uses 1..numChannels
		~oscFuncs = List.new;
		~listeners = IdentityDictionary[
			\loud -> nil,
			\onset -> nil,
			\pitch -> nil,
			\spectral -> nil,
			\mfcc -> nil,
			\mel -> nil,
			\snapshotPitch -> nil,
			\snapshotSpectral -> nil,
			\snapshotMfcc -> nil,
			\snapshotMel -> nil
		];
		~cmdPeriodFunc = nil;
		~serverQuitFunc = nil;

		// Validate logical channel index (1..numChannels) -> returns 0-based index
		~prCheckCh = { |self, ch|
			var idx = ch.asInteger - 1;
			if ((idx < 0) or: { idx >= self[\numChannels] }) {
				Error(("Channel index out of range (1.." ++ self[\numChannels] ++ "): " ++ ch)).throw;
			};
			idx
		};

		// Allocate all 16 channel Groups, Buses, Synths, and internal OSCFunc listeners
		// Must be called inside a Routine (calls server.sync) after ~adLoadSynthDefs
		~init = { |self, activeChannels|
			var s = self[\server];
			activeChannels = activeChannels ?? { [1] };

			if (self[\initialized]) {
				self.cleanup;
			};

			// Test source group sits BEFORE channelsGroup for zero-block-delay internal injection
			self[\testGroup] = Group.head(s);
			self[\channelsGroup] = Group.after(self[\testGroup]);
			self[\hwMeterGroup] = Group.tail(s);
			self[\numHwMeterCh] = (s.options.numInputBusChannels ?? { 16 }).asInteger.clip(1, 64);
			self[\hwLevelsDb] = Array.fill(self[\numHwMeterCh], -120.0);
			((self[\numHwMeterCh] + 15) div: 16).do { |bIdx|
				Synth(\ad_hw_meter_16, [
					\blockIdx, bIdx,
					\startBus, bIdx * 16,
					\rate, 10
				], self[\hwMeterGroup], \addToTail);
			};

			self[\numChannels].do { |i|
				var chId = i + 1;
				var chGroup = Group.tail(self[\channelsGroup]);
				var buses = IdentityDictionary[
					\extBus -> Bus.audio(s, 1),
					\rawBus -> Bus.audio(s, 1),
					\sigBus -> Bus.audio(s, 1),
					\preBus -> Bus.control(s, 3),
					\onsetTrigBus -> Bus.control(s, 1),
					\loudBus -> Bus.control(s, 4),
					\pitchBus -> Bus.control(s, 3),
					\spectralBus -> Bus.control(s, 12)
				];
				var synths = IdentityDictionary[
					\preproc -> Synth(\ad_preproc, [
						\inBus, i,
						\extBus, buses[\extBus].index,
						\useExtBus, 0,
						\rawBus, buses[\rawBus].index,
						\sigBus, buses[\sigBus].index,
						\preBus, buses[\preBus].index
					], chGroup, \addToTail),

					\onsetLoud -> Synth(\ad_onset_loud, [
						\chId, chId,
						\rawBus, buses[\rawBus].index,
						\preBus, buses[\preBus].index,
						\onsetTrigBus, buses[\onsetTrigBus].index,
						\loudBus, buses[\loudBus].index
					], chGroup, \addToTail),

					\pitch -> Synth(\ad_pitch, [
						\chId, chId,
						\sigBus, buses[\sigBus].index,
						\onsetTrigBus, buses[\onsetTrigBus].index,
						\pitchBus, buses[\pitchBus].index
					], chGroup, \addToTail),

					\spectral -> Synth(\ad_spectral, [
						\chId, chId,
						\sigBus, buses[\sigBus].index,
						\onsetTrigBus, buses[\onsetTrigBus].index,
						\spectralBus, buses[\spectralBus].index
					], chGroup, \addToTail),

					\mfccMel -> Synth(\ad_mfcc_mel, [
						\chId, chId,
						\sigBus, buses[\sigBus].index,
						\onsetTrigBus, buses[\onsetTrigBus].index
					], chGroup, \addToTail)
				];

				self[\channels][i] = IdentityDictionary[
					\chId -> chId,
					\hwBus -> i, // 0-based physical input bus (0..63 for Dante/interfaces)
					\name -> ("Tranche " ++ chId),
					\group -> chGroup,
					\buses -> buses,
					\synths -> synths,
					\testSynth -> nil,
					\testBuf -> nil,
					\active -> false,
					\analyses -> IdentityDictionary[
						\loudness -> true,
						\onset -> true,
						\pitch -> true,
						\spectral -> true,
						\mfccMel -> false,
						\meta -> true,
						\ml -> false
					],
					\blockActive -> IdentityDictionary[
						\pitch -> true,
						\spectral -> true,
						\mfccMel -> false // optional heavy block bypassed by default
					],
					\params -> IdentityDictionary[
						\inBus -> i,
						\analysisGainDb -> 0.0,
						\hpfFreq -> 40.0,
						\hpfBypass -> 0,
						\lpfFreq -> 18000.0,
						\lpfBypass -> 1,
						\gateThreshDb -> -90.0,
						\gateHystDb -> 3.0,
						\gateAttackMs -> 2.0,
						\gateReleaseMs -> 80.0,
						\onsetMode -> 0,
						\onsetUseGate -> 0,
						\slideAttackMs -> 5.0,
						\slideDecayMs -> 50.0,
						\grainerGain -> 4.0,
						\grainerThresh -> 40.0,
						\grainerHyst -> 2.0,
						\ampOnThresh -> 6.0,
						\ampOffThresh -> 3.0,
						\ampFloor -> -60.0,
						\ampMinSlice -> 4410,
						\ampFastUp -> 10,
						\ampFastDown -> 200,
						\ampSlowUp -> 500,
						\ampSlowDown -> 500,
						\ampHpf -> 85.0,
						\onsetMetric -> 2,
						\specThresh -> 0.5,
						\specFilterSize -> 5,
						\specMinSlice -> 10,
						\specFrameDelta -> 0,
						\antibisMs -> 150.0,
						\proba -> 100.0,
						\pitchAlgo -> 2,
						\pitchMinFreq -> 20.0,
						\pitchMaxFreq -> 10000.0,
						\specMinFreq -> 20.0,
						\specMaxFreq -> 20000.0,
						\noveltyAlgo -> 0,
						\mfccMinFreq -> 20.0,
						\mfccMaxFreq -> 20000.0,
						\mfccStartCoeff -> 1,
						\melScale -> 0,
						\replyRate -> 50.0,
						\rtEnabled -> 1,
						\snapshotEnabled -> 1,
						\snapshotDelayMs -> 15.0
					],
					\latest -> IdentityDictionary[
						\loud -> nil,
						\onset -> nil,
						\pitch -> nil,
						\spectral -> nil,
						\mfcc -> nil,
						\mel -> nil,
						\snapshotPitch -> nil,
						\snapshotSpectral -> nil,
						\snapshotMfcc -> nil,
						\snapshotMel -> nil
					]
				];
			};

			s.sync;

			// Apply initial active/bypass states
			self[\numChannels].do { |i|
				var chId = i + 1;
				var isAct = activeChannels.includes(chId);
				self.setChannelActive(chId, isAct);
			};

			self.prRegisterOsc;

			// Register clean shutdown hooks
			self[\cmdPeriodFunc] = { self.cleanup };
			self[\serverQuitFunc] = { self.prCleanupClientOnly };
			CmdPeriod.add(self[\cmdPeriodFunc]);
			ServerQuit.add(self[\serverQuitFunc], s);

			self[\initialized] = true;
			s.sync;
			("[dsp_manager] Initialized " ++ self[\numChannels] ++ " channels (active: " ++ activeChannels ++ ").").postln;
		};

		~prRegisterOsc = { |self|
			var addHandler = { |path, key, parser|
				var fn = OSCFunc({ |msg|
					var chId = msg[3].asInteger;
					var idx = chId - 1;
					if ((idx >= 0) and: { idx < self[\numChannels] }) {
						var chDict = self[\channels][idx];
						var allow = if (key == \onset) {
							chDict[\analyses][\onset] === true
						} { true };
						if (allow) {
							var data = parser.value(msg[4..]);
							var cb = self[\listeners][key];
							chDict[\latest][key] = data;
							if (cb.notNil) { cb.value(chId, data) };
						};
					};
				}, path, self[\server].addr);
				self[\oscFuncs].add(fn);
			};

			self[\oscFuncs].add(OSCFunc({ |msg|
				var bIdx = msg[3].asInteger;
				var offset = bIdx * 16;
				var nCh = self[\numHwMeterCh];
				16.do { |j|
					var dst = offset + j;
					if ((dst >= 0) and: { dst < nCh } and: { (4 + j) < msg.size }) {
						self[\hwLevelsDb][dst] = msg[4 + j].asFloat;
					};
				};
			}, '/ad/hw_levels', self[\server].addr));

			addHandler.value('/ad/dsp/loud', \loud, { |v|
				IdentityDictionary[
					\loudnessDb -> v[0],
					\truePeakDb -> v[1],
					\loudnessDeriv -> v[2],
					\grainerEnv -> v[3],
					\rmsDb -> v[4],
					\peakDb -> v[5],
					\gateOpen -> v[6]
				]
			});

			addHandler.value('/ad/dsp/onset', \onset, { |v|
				IdentityDictionary[
					\onsetMode -> v[0].asInteger,
					\loudnessDb -> v[1],
					\truePeakDb -> v[2],
					\grainerEnv -> v[3],
					\gateOpen -> v[4]
				]
			});

			addHandler.value('/ad/dsp/pitch', \pitch, { |v|
				IdentityDictionary[
					\pitchMidi -> v[0],
					\pitchHz -> v[1],
					\pitchConf -> v[2]
				]
			});

			addHandler.value('/ad/dsp/snapshot/pitch', \snapshotPitch, { |v|
				IdentityDictionary[
					\pitchMidi -> v[0],
					\pitchHz -> v[1],
					\pitchConf -> v[2]
				]
			});

			addHandler.value('/ad/dsp/spectral', \spectral, { |v|
				IdentityDictionary[
					\centroid -> v[0],
					\spread -> v[1],
					\skewness -> v[2],
					\kurtosis -> v[3],
					\rolloffLow -> v[4],
					\rolloffMid -> v[5],
					\rolloffHigh -> v[6],
					\flatness -> v[7],
					\crest -> v[8],
					\novelty -> v[9],
					\centroidDeriv -> v[10],
					\flatnessDeriv -> v[11]
				]
			});

			addHandler.value('/ad/dsp/snapshot/spectral', \snapshotSpectral, { |v|
				IdentityDictionary[
					\centroid -> v[0],
					\spread -> v[1],
					\skewness -> v[2],
					\kurtosis -> v[3],
					\rolloffLow -> v[4],
					\rolloffMid -> v[5],
					\rolloffHigh -> v[6],
					\flatness -> v[7],
					\crest -> v[8],
					\novelty -> v[9],
					\centroidDeriv -> v[10],
					\flatnessDeriv -> v[11]
				]
			});

			addHandler.value('/ad/dsp/mfcc', \mfcc, { |v| v.asArray });
			addHandler.value('/ad/dsp/mel', \mel, { |v| v.asArray });
			addHandler.value('/ad/dsp/snapshot/mfcc', \snapshotMfcc, { |v| v.asArray });
			addHandler.value('/ad/dsp/snapshot/mel', \snapshotMel, { |v| v.asArray });
		};

		// Register callback for any stream key (\loud, \onset, \pitch, \spectral, \mfcc, \mel, \snapshot*)
		~on = { |self, key, func|
			self[\listeners][key] = func;
		};

		// Granular DSP Bypass: enable/disable entire channel Group while preserving per-block bypass state
		~setChannelActive = { |self, ch, bool|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			chDict[\active] = bool.asBoolean;
			chDict[\group].run(chDict[\active]);
			if (chDict[\active]) {
				// Re-apply per-block bypasses because Group:run(true) wakes all child nodes
				[\pitch, \spectral, \mfccMel].do { |blk|
					chDict[\synths][blk].run(chDict[\blockActive][blk]);
				};
			};
		};

		// Granular DSP Bypass: enable/disable individual heavy block (\pitch, \spectral, \mfccMel)
		~setBlockActive = { |self, ch, blockSym, bool|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			if (chDict[\blockActive].includesKey(blockSym).not) {
				Error(("Unknown bypassable block: " ++ blockSym ++ " (expected \\pitch, \\spectral, \\mfccMel)")).throw;
			};
			chDict[\blockActive][blockSym] = bool.asBoolean;
			if (chDict[\analyses].includesKey(blockSym)) {
				chDict[\analyses][blockSym] = bool.asBoolean;
			};
			if (chDict[\active]) {
				chDict[\synths][blockSym].run(chDict[\blockActive][blockSym]);
			};
		};

		// Enable/disable any logical analysis module (\loudness, \onset, \pitch, \spectral, \mfccMel, \meta, \ml)
		~setAnalysisEnabled = { |self, ch, keySym, bool|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var sym = keySym.asSymbol;
			var flag = bool.asBoolean;
			chDict[\analyses][sym] = flag;
			if ([\pitch, \spectral, \mfccMel].includes(sym)) {
				self.setBlockActive(ch, sym, flag);
			};
			// Enabling ML timbre classifier automatically activates its required MFCC & Spectral blocks
			if ((sym == \ml) and: { flag }) {
				self.setBlockActive(ch, \mfccMel, true);
				self.setBlockActive(ch, \spectral, true);
			};
		};

		// Assign physical input bus (1-based: 1..64 for Dante / multi-channel audio interfaces)
		~setHwBus = { |self, ch, hwIn1Based|
			var idx = self.prCheckCh(ch);
			var maxIn = (self[\server].options.numInputBusChannels ?? { 16 }).asInteger.max(1);
			var bus0 = (hwIn1Based.asInteger - 1).clip(0, maxIn - 1);
			self[\channels][idx][\hwBus] = bus0;
			self.setParam(ch, \inBus, bus0);
		};

		// Set any DSP parameter by name; routes automatically to the owning Synth(s)
		~setParam = { |self, ch, key, value|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var target = paramRouting[key.asSymbol];
			if (target.isNil) {
				Error(("Unknown DSP parameter: " ++ key)).throw;
			};
			chDict[\params][key.asSymbol] = value;
			switch (target,
				\allAnalyzers, {
					[\onsetLoud, \pitch, \spectral, \mfccMel].do { |blk|
						chDict[\synths][blk].set(key, value);
					};
				},
				\snapshotBlocks, {
					[\pitch, \spectral, \mfccMel].do { |blk|
						chDict[\synths][blk].set(key, value);
					};
				},
				{
					chDict[\synths][target].set(key, value);
				}
			);
		};

		~setChannelName = { |self, ch, name|
			var idx = self.prCheckCh(ch);
			self[\channels][idx][\name] = name.asString;
		};

		// Switch between hardware SoundIn (0..15) and internal test bus
		~setInputSource = { |self, ch, mode = \hardware, hwBus|
			var idx = self.prCheckCh(ch);
			if (hwBus.notNil) {
				self.setParam(ch, \inBus, hwBus.asInteger);
			};
			self.setParam(ch, \useExtBus, if (mode == \internal) { 1 } { 0 });
		};

		// Start a silent synthetic test signal feeding channel ch's internal extBus
		~startTestSource = { |self, ch, mode = 0, freq = 440.0, rate = 2.0, amp = 0.5|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			self.stopTestSource(ch);
			self.setInputSource(ch, \internal);
			chDict[\testSynth] = Synth(\ad_test_source, [
				\outBus, chDict[\buses][\extBus].index,
				\mode, mode,
				\freq, freq,
				\rate, rate,
				\amp, amp
			], self[\testGroup], \addToTail);
		};

		// Start a silent looping audio file player feeding channel ch's internal extBus
		~startFileSource = { |self, ch, filePath, amp = 0.85, rate = 1.0, onReady = nil|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			var pathStr = filePath.asString;
			self.stopTestSource(ch);
			if (File.exists(pathStr)) {
				self.setInputSource(ch, \internal);
				chDict[\testBuf] = Buffer.readChannel(self[\server], pathStr, channels: [0], action: { |buf|
					if (chDict[\testBuf] === buf) {
						chDict[\testSynth] = Synth(\ad_file_player, [
							\outBus, chDict[\buses][\extBus].index,
							\bufnum, buf.bufnum,
							\amp, amp,
							\rate, rate,
							\loop, 1
						], self[\testGroup], \addToTail);
						if (onReady.notNil) { onReady.value(true, pathStr) };
					};
				});
				true
			} {
				if (onReady.notNil) { onReady.value(false, pathStr) };
				false
			}
		};

		~stopTestSource = { |self, ch|
			var idx = self.prCheckCh(ch);
			var chDict = self[\channels][idx];
			if (chDict[\testSynth].notNil) {
				chDict[\testSynth].free;
				chDict[\testSynth] = nil;
			};
			if (chDict[\testBuf].notNil) {
				chDict[\testBuf].free;
				chDict[\testBuf] = nil;
			};
		};

		~getChannel = { |self, ch|
			var idx = self.prCheckCh(ch);
			self[\channels][idx]
		};

		~prCleanupClientOnly = { |self|
			self[\oscFuncs].do(_.free);
			self[\oscFuncs].clear;
			self[\channels].do { |chDict|
				if (chDict.notNil) {
					if (chDict[\testBuf].notNil) { chDict[\testBuf].free; chDict[\testBuf] = nil };
					chDict[\buses].do(_.free);
				};
			};
			self[\channels] = Array.newClear(self[\numChannels]);
			self[\testGroup] = nil;
			self[\channelsGroup] = nil;
			self[\hwMeterGroup] = nil;
			self[\initialized] = false;
		};

		~cleanup = { |self|
			if (self[\cmdPeriodFunc].notNil) {
				CmdPeriod.remove(self[\cmdPeriodFunc]);
				self[\cmdPeriodFunc] = nil;
			};
			if (self[\serverQuitFunc].notNil) {
				ServerQuit.remove(self[\serverQuitFunc], self[\server]);
				self[\serverQuitFunc] = nil;
			};
			self[\oscFuncs].do(_.free);
			self[\oscFuncs].clear;
			if (self[\server].serverRunning) {
				if (self[\hwMeterGroup].notNil) { self[\hwMeterGroup].free };
				if (self[\testGroup].notNil) { self[\testGroup].free };
				if (self[\channelsGroup].notNil) { self[\channelsGroup].free };
			};
			self[\channels].do { |chDict|
				if (chDict.notNil) {
					if (chDict[\testBuf].notNil) { chDict[\testBuf].free; chDict[\testBuf] = nil };
					chDict[\buses].do(_.free);
				};
			};
			self[\channels] = Array.newClear(self[\numChannels]);
			self[\testGroup] = nil;
			self[\channelsGroup] = nil;
			self[\hwMeterGroup] = nil;
			self[\initialized] = false;
		};
	};

	mgr.know = true;
	mgr
};
)
