// analysis-and-descriptors — Machine-Local Hardware & Network Configuration (sclang)
//
// Strictly separate from Cuelist files (`cues/*.json`):
// Stores audio interface (inDevice/outDevice), sample rate, buffer size, local network
// interface for OSC sending, local control/UI ports, and per-target host:port overrides
// in `config/machine.json`. Never saved inside Cue files.

(
~adCreateMachineConfig = { |configPath|
	var mc = Environment.make;

	mc.use {
		~configPath = configPath.asString;
		~data = nil;

		~defaultDict = { |self|
			Dictionary[
				"schemaVersion" -> 1,
				"audio" -> Dictionary[
					"inDevice" -> "",
					"outDevice" -> "",
					"sampleRate" -> 0,
					"hardwareBufferSize" -> 0,
					"numInputBusChannels" -> 16
				],
				"network" -> Dictionary[
					"aoipInterface" -> "",
					"oscInterface" -> "lo0",
					"oscControlPort" -> 57120,
					"uiRecvPort" -> 57121,
					"uiPushPort" -> 57122,
					"webHost" -> "127.0.0.1",
					"webPort" -> 8080,
					"broadcastEnabled" -> false,
					"targetOverrides" -> Dictionary.new
				],
				"midi" -> Dictionary[
					"inputDevice" -> "",
					"transport" -> Dictionary.new
				]
			]
		};

		~load = { |self|
			var defs = self.defaultDict;
			if (File.exists(self[\configPath])) {
				try {
					var loaded = ~adJsonReadFile.value(self[\configPath]);
					var audio = loaded["audio"] ?? { Dictionary.new };
					var net = loaded["network"] ?? { Dictionary.new };
					var midi = loaded["midi"] ?? { Dictionary.new };
					defs["audio"].keysValuesDo { |k, v|
						if (audio[k].isNil) { audio[k] = v };
					};
					defs["network"].keysValuesDo { |k, v|
						if (net[k].isNil) { net[k] = v };
					};
					defs["midi"].keysValuesDo { |k, v|
						if (midi[k].isNil) { midi[k] = v };
					};
					loaded["schemaVersion"] = loaded["schemaVersion"] ?? { 1 };
					loaded["audio"] = audio;
					loaded["network"] = net;
					loaded["midi"] = midi;
					self[\data] = loaded;
				} { |err|
					("WARNING [machine_config]: failed to read " ++ self[\configPath] ++ " (" ++ err.errorString ++ "); using defaults.").postln;
					self[\data] = defs;
				};
			} {
				self[\data] = defs;
			};
			self[\data]
		};

		~save = { |self|
			var dir = PathName(self[\configPath]).pathOnly;
			if (dir.notEmpty and: { File.exists(dir).not }) {
				File.mkdir(dir);
			};
			if (self[\data].isNil) { self[\data] = self.defaultDict };
			~adJsonWriteFile.value(self[\configPath], self[\data], 2);
			("[machine_config] Saved machine config to " ++ self[\configPath]).postln;
			self[\data]
		};

		// Enumerate live macOS CoreAudio input & output devices
		~scanAudioDevices = { |self|
			var ins = try { ServerOptions.inDevices.asArray } { [] };
			var outs = try { ServerOptions.outDevices.asArray } { [] };
			Dictionary[
				"inDevices" -> ins,
				"outDevices" -> outs,
				"sampleRates" -> [0, 44100, 48000, 88200, 96000],
				"bufferSizes" -> [0, 128, 256, 512, 1024]
			]
		};

		// Enumerate active IPv4 network interfaces (cross-platform: macOS, Linux, Windows fallback)
		~scanNetworkInterfaces = { |self|
			var pyCmd = "python3 -c 'import json, platform, re, socket, subprocess\n"
				++ "out = []\n"
				++ "sysname = platform.system()\n"
				++ "if sysname == \"Darwin\":\n"
				++ "  labels = {\"lo0\": \"Localhost (Loopback)\"}\n"
				++ "  try:\n"
				++ "    hw = subprocess.check_output([\"networksetup\", \"-listallhardwareports\"], text=True)\n"
				++ "    port = None\n"
				++ "    for ln in hw.splitlines():\n"
				++ "      if ln.startswith(\"Hardware Port:\"): port = ln.split(\":\", 1)[1].strip()\n"
				++ "      elif ln.startswith(\"Device:\") and port: labels[ln.split(\":\", 1)[1].strip()] = port\n"
				++ "  except Exception: pass\n"
				++ "  try:\n"
				++ "    ifc = subprocess.check_output([\"ifconfig\"], text=True)\n"
				++ "    cur = None\n"
				++ "    for ln in ifc.splitlines():\n"
				++ "      if not ln.startswith(\"\\t\") and \":\" in ln: cur = ln.split(\":\")[0]\n"
				++ "      m = re.search(r\"inet (\\d+\\.\\d+\\.\\d+\\.\\d+)(?:.*broadcast (\\d+\\.\\d+\\.\\d+\\.\\d+))?\", ln)\n"
				++ "      if cur and m:\n"
				++ "        ip = m.group(1)\n"
				++ "        bc = m.group(2) or ip\n"
				++ "        out.append({\"id\": cur, \"label\": labels.get(cur, cur), \"ip\": ip, \"broadcast\": bc})\n"
				++ "  except Exception: pass\n"
				++ "elif sysname == \"Linux\":\n"
				++ "  try:\n"
				++ "    raw = subprocess.check_output([\"ip\", \"-o\", \"-4\", \"addr\", \"show\"], text=True)\n"
				++ "    for ln in raw.splitlines():\n"
				++ "      m = re.search(r\"^\\d+:\\s+(\\S+)\\s+inet\\s+(\\d+\\.\\d+\\.\\d+\\.\\d+)/\\d+(?:\\s+brd\\s+(\\d+\\.\\d+\\.\\d+\\.\\d+))?\", ln)\n"
				++ "      if m:\n"
				++ "        out.append({\"id\": m.group(1), \"label\": m.group(1), \"ip\": m.group(2), \"broadcast\": m.group(3) or m.group(2)})\n"
				++ "  except Exception: pass\n"
				++ "else:\n"
				++ "  try:\n"
				++ "    ip = socket.gethostbyname(socket.gethostname())\n"
				++ "    out.append({\"id\": \"lan0\", \"label\": \"LAN\", \"ip\": ip, \"broadcast\": ip})\n"
				++ "  except Exception: pass\n"
				++ "if not any(x[\"ip\"] == \"127.0.0.1\" for x in out):\n"
				++ "  out.insert(0, {\"id\": \"lo0\", \"label\": \"Localhost (Loopback)\", \"ip\": \"127.0.0.1\", \"broadcast\": \"127.0.0.1\"})\n"
				++ "print(json.dumps(out))'";
			var raw = try { pyCmd.unixCmdGetStdOut.stripWhiteSpace } { "" };
			if (raw.notEmpty) {
				try { ~adJsonParse.value(raw) } {
					[Dictionary["id" -> "lo0", "label" -> "Localhost", "ip" -> "127.0.0.1", "broadcast" -> "127.0.0.1"]]
				}
			} {
				[Dictionary["id" -> "lo0", "label" -> "Localhost", "ip" -> "127.0.0.1", "broadcast" -> "127.0.0.1"]]
			}
		};

		// Build ordered safe fallback audio configs when initial boot fails
		// (handles macOS CoreAudio input/output sample-rate mismatches such as
		// 44.1 kHz Built-in Mic + 48 kHz Dante Virtual Soundcard / speakers).
		~fallbackAudioCandidates = { |self|
			var ins = try { ServerOptions.inDevices.asArray } { [] };
			var outs = try { ServerOptions.outDevices.asArray } { [] };
			var duplex = ins.select { |d| outs.includesEqual(d) };
			var deprioritized = ["ZoomAudioDevice", "EPSON", "Teams", "BlackHole"];
			var prioritizedDuplex = List.new;
			var secondaryDuplex = List.new;
			var candidates = List.new;
			var curIn = (self[\data]["audio"]["inDevice"] ?? { "" }).asString;
			var curOut = (self[\data]["audio"]["outDevice"] ?? { "" }).asString;
			var curSr = (self[\data]["audio"]["sampleRate"] ?? { 0 }).asInteger;

			// 1. System Default Auto SR (only if we didn't already fail on it)
			if (curIn.notEmpty or: { curOut.notEmpty } or: { curSr != 0 }) {
				candidates.add(Dictionary[
					"label" -> "System Default (Auto SR)",
					"inDevice" -> "", "outDevice" -> "", "sampleRate" -> 0, "hardwareBufferSize" -> 0
				]);
			};

			// 2. Full-duplex devices (same clock for input & output — never suffers SR mismatch!)
			//    Prioritize real hardware / Dante interfaces before utility virtual drivers.
			duplex.do { |dev|
				var s = dev.asString;
				var isLow = deprioritized.any { |kw| s.containsi(kw) };
				if (s.containsi("Dante")) {
					prioritizedDuplex.addFirst(s);
				} {
					if (isLow) { secondaryDuplex.add(s) } { prioritizedDuplex.add(s) };
				};
			};
			(prioritizedDuplex ++ secondaryDuplex).do { |dev|
				if ((dev != curIn) or: { dev != curOut } or: { curSr != 0 }) {
					candidates.add(Dictionary[
						"label" -> ("Duplex: " ++ dev ++ " (Auto SR)"),
						"inDevice" -> dev, "outDevice" -> dev, "sampleRate" -> 0, "hardwareBufferSize" -> 0
					]);
				};
			};

			// 3. Explicit 48 kHz & 44.1 kHz on System Default (syncs built-in Mic + Speakers)
			[48000, 44100].do { |sr|
				candidates.add(Dictionary[
					"label" -> ("System Default @ " ++ sr ++ " Hz"),
					"inDevice" -> "", "outDevice" -> "", "sampleRate" -> sr, "hardwareBufferSize" -> 0
				]);
			};

			candidates.asArray
		};

		// Apply audio settings to ServerOptions prior to boot / reboot
		~applyAudioOptions = { |self, server|
			var a = self[\data]["audio"];
			var inDev = (a["inDevice"] ?? { "" }).asString;
			var outDev = (a["outDevice"] ?? { "" }).asString;
			var sr = (a["sampleRate"] ?? { 0 }).asInteger;
			var buf = (a["hardwareBufferSize"] ?? { 0 }).asInteger;
			var numIn = (a["numInputBusChannels"] ?? { 16 }).asInteger.clip(1, 128);
			var outs = try { ServerOptions.outDevices.asArray } { [] };
			var resolvedOut = if (outDev.notEmpty) {
				outDev
			} {
				// Auto-match output device to input device when available so high sample rates
				// (88.2 / 96 kHz on KT-USB, Fireface UCX, BlackHole) are never blocked by 48 kHz speakers!
				if (inDev.notEmpty and: { outs.includesEqual(inDev) }) { inDev } { nil }
			};

			server.options.inDevice = if (inDev.notEmpty) { inDev } { nil };
			server.options.outDevice = resolvedOut;
			server.options.sampleRate = if (sr > 0) { sr } { nil };
			server.options.hardwareBufferSize = if (buf > 0) { buf } { nil };
			server.options.numInputBusChannels = numIn;
			server.options.numOutputBusChannels = 2;
			server.options.memSize = 65536;
			server.options.numAudioBusChannels = 1024;
			server.options.numControlBusChannels = 16384;
		};

		// Apply machine-local OSC network overrides onto oscRouter without mutating Cue files
		~applyNetworkOverrides = { |self, router|
			var net = self[\data]["network"];
			var overrides = net["targetOverrides"];
			var bcEnabled = (net["broadcastEnabled"] ?? { false }).asBoolean;
			var anyBroadcast = bcEnabled;

			if (overrides.isKindOf(Dictionary)) {
				overrides.keysValuesDo { |tid, ov|
					if (ov.isKindOf(Dictionary)) {
						var host = ov["host"];
						var port = ov["port"];
						if (host.notNil and: { host.asString.endsWith(".255") }) {
							anyBroadcast = true;
						};
						router.applyMachineOverride(tid, host, port);
					};
				};
			};
			NetAddr.broadcastFlag = anyBroadcast;
		};

		~updateAudio = { |self, audioDict|
			var a = self[\data]["audio"];
			["inDevice", "outDevice", "sampleRate", "hardwareBufferSize", "numInputBusChannels"].do { |k|
				if (audioDict[k].notNil) { a[k] = audioDict[k] };
			};
			self.save
		};

		~updateNetwork = { |self, netDict|
			var n = self[\data]["network"];
			["aoipInterface", "oscInterface", "oscControlPort", "uiRecvPort", "uiPushPort", "webHost", "webPort", "broadcastEnabled"].do { |k|
				if (netDict[k].notNil) { n[k] = netDict[k] };
			};
			if (netDict["targetOverrides"].isKindOf(Dictionary)) {
				n["targetOverrides"] = netDict["targetOverrides"];
			};
			self.save
		};

		~updateMidi = { |self, midiDict|
			var m = self[\data]["midi"] ?? { Dictionary["inputDevice" -> "", "transport" -> Dictionary.new] };
			if (midiDict["inputDevice"].notNil) { m["inputDevice"] = midiDict["inputDevice"].asString };
			if (midiDict["transport"].isKindOf(Dictionary)) { m["transport"] = midiDict["transport"].copy };
			self[\data]["midi"] = m;
			self.save
		};

		~applyMidiConfig = { |self, cuelist|
			var m = self[\data]["midi"];
			if (cuelist.notNil and: { m.isKindOf(Dictionary) }) {
				cuelist.setMidiDeviceFilter(m["inputDevice"] ?? { "" });
				cuelist[\midiTransport].clear;
				if (m["transport"].isKindOf(Dictionary)) {
					m["transport"].keysValuesDo { |act, td|
						if (td.isKindOf(Dictionary)) { cuelist[\midiTransport][act.asString] = td.copy };
					};
				};
				if ((m["inputDevice"] ?? { "" }).asString.notEmpty or: { cuelist[\midiTransport].notEmpty }) {
					cuelist.enableMidiControl(true);
				};
			};
		};

		~buildHardwareReport = { |self|
			var audioScan = self.scanAudioDevices;
			var netIfaces = self.scanNetworkInterfaces;
			Dictionary[
				"config" -> self[\data],
				"inDevices" -> audioScan["inDevices"],
				"outDevices" -> audioScan["outDevices"],
				"sampleRates" -> audioScan["sampleRates"],
				"bufferSizes" -> audioScan["bufferSizes"],
				"networkInterfaces" -> netIfaces
			]
		};
	};

	mc.know = true;
	mc.load;
	mc
};
)
