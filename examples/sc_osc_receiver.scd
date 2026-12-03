// analysis-and-descriptors — Minimal SuperCollider OSC Receiver Example
//
// Evaluates inside SuperCollider IDE (or sclang) to receive descriptors from
// analysis-and-descriptors on UDP port 9000 and optionally trigger Cues on port 57120.
//
// Usage:
//   1. Start analysis-and-descriptors (`./launch.command`) and load `example_show.json`
//      (or route descriptors to destination 127.0.0.1:9000).
//   2. Evaluate the block below (Cmd+Enter in SuperCollider IDE).

(
var listenPort = 9000;
var ctrlAddr = NetAddr("127.0.0.1", 57120);

if (~adExampleFuncs.notNil) { ~adExampleFuncs.do(_.free) };
~adExampleFuncs = [
	OSCFunc({ |msg|
		("[OSC] Loudness: " ++ msg[1].asFloat.round(0.001)).postln;
	}, '/video/ch1/loudness', recvPort: listenPort),

	OSCFunc({ |msg|
		("[OSC] ONSET TRIGGER! args=" ++ msg.copyToEnd(1)).postln;
	}, '/video/ch1/onset', recvPort: listenPort),

	OSCFunc({ |msg|
		("[OSC] Pitch: " ++ msg[1].asFloat.round(0.01)).postln;
	}, '/video/ch1/pitch', recvPort: listenPort),

	OSCFunc({ |msg|
		("[OSC] Musical Energy: " ++ msg[1].asFloat.round(0.001)).postln;
	}, '/ch1/meta/energy', recvPort: listenPort),

	OSCFunc({ |msg|
		("[OSC] ML Timbre Class: " ++ msg[1]).postln;
	}, '/ch1/ml/class', recvPort: listenPort)
];

~adCtrl = ctrlAddr; // Call ~adCtrl.sendMsg('/cue/next') or ~adCtrl.sendMsg('/cue/go', 0) anytime!
("Listening for analysis-and-descriptors OSC on UDP port " ++ listenPort ++ ".").postln;
"Send ~adCtrl.sendMsg('/cue/next') to advance Cues remotely.".postln;
)

// To stop listening:
// ~adExampleFuncs.do(_.free);
