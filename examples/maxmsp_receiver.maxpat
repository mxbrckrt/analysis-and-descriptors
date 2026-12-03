{
  "patcher": {
    "fileversion": 1,
    "appversion": {
      "major": 8,
      "minor": 6,
      "revision": 0,
      "architecture": "x64",
      "modernui": 1
    },
    "classnamespace": "box",
    "rect": [100.0, 100.0, 820.0, 440.0],
    "bglocked": 0,
    "openinpresentation": 0,
    "default_fontsize": 12.0,
    "default_fontname": "Arial",
    "gridonopen": 1,
    "gridsize": [15.0, 15.0],
    "boxes": [
      {
        "box": {
          "id": "obj-title",
          "maxclass": "comment",
          "fontsize": 15.0,
          "fontface": 1,
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [24.0, 18.0, 760.0, 24.0],
          "text": "analysis-and-descriptors — Vanilla Max/MSP OSC Receiver Example (UDP port 9000, zero external packages)"
        }
      },
      {
        "box": {
          "id": "obj-sub",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [24.0, 44.0, 760.0, 20.0],
          "text": "Load example_show.json (or route Strip 1 to target 'video' 127.0.0.1:9000) and start any Test Source or microphone to see values move."
        }
      },
      {
        "box": {
          "id": "obj-udp",
          "maxclass": "newobj",
          "numinlets": 1,
          "numoutlets": 1,
          "outlettype": [""],
          "patching_rect": [24.0, 82.0, 100.0, 22.0],
          "text": "udpreceive 9000"
        }
      },
      {
        "box": {
          "id": "obj-gate-lbl",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [224.0, 82.0, 160.0, 20.0],
          "text": "<- Print all incoming OSC"
        }
      },
      {
        "box": {
          "id": "obj-print-tog",
          "maxclass": "toggle",
          "numinlets": 1,
          "numoutlets": 1,
          "outlettype": ["int"],
          "parameter_enable": 0,
          "patching_rect": [192.0, 81.0, 24.0, 24.0]
        }
      },
      {
        "box": {
          "id": "obj-gate",
          "maxclass": "newobj",
          "numinlets": 2,
          "numoutlets": 1,
          "outlettype": [""],
          "patching_rect": [192.0, 114.0, 42.0, 22.0],
          "text": "gate"
        }
      },
      {
        "box": {
          "id": "obj-print",
          "maxclass": "newobj",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [192.0, 146.0, 85.0, 22.0],
          "text": "print AD_OSC"
        }
      },
      {
        "box": {
          "id": "obj-route",
          "maxclass": "newobj",
          "numinlets": 1,
          "numoutlets": 7,
          "outlettype": ["", "", "", "", "", "", ""],
          "patching_rect": [24.0, 184.0, 720.0, 22.0],
          "text": "route /video/ch1/loudness /video/ch1/onset /video/ch1/pitch /video/ch1/centroid /ch1/meta/energy /ch1/ml/class"
        }
      },
      {
        "box": {
          "id": "obj-lbl-loud",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [24.0, 218.0, 95.0, 20.0],
          "text": "Loudness (0..1)"
        }
      },
      {
        "box": {
          "id": "obj-loud-num",
          "maxclass": "flonum",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", "bang"],
          "parameter_enable": 0,
          "patching_rect": [24.0, 240.0, 62.0, 22.0]
        }
      },
      {
        "box": {
          "id": "obj-loud-ms",
          "maxclass": "multislider",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", ""],
          "parameter_enable": 0,
          "patching_rect": [24.0, 270.0, 100.0, 110.0],
          "setminmax": [0.0, 1.0],
          "setstyle": 5
        }
      },
      {
        "box": {
          "id": "obj-lbl-onset",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [140.0, 218.0, 95.0, 20.0],
          "text": "Onset Trigger"
        }
      },
      {
        "box": {
          "id": "obj-onset-bang",
          "maxclass": "button",
          "numinlets": 1,
          "numoutlets": 1,
          "outlettype": ["bang"],
          "parameter_enable": 0,
          "patching_rect": [140.0, 244.0, 44.0, 44.0]
        }
      },
      {
        "box": {
          "id": "obj-lbl-pitch",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [256.0, 218.0, 95.0, 20.0],
          "text": "Pitch (norm)"
        }
      },
      {
        "box": {
          "id": "obj-pitch-num",
          "maxclass": "flonum",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", "bang"],
          "parameter_enable": 0,
          "patching_rect": [256.0, 240.0, 62.0, 22.0]
        }
      },
      {
        "box": {
          "id": "obj-pitch-ms",
          "maxclass": "multislider",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", ""],
          "parameter_enable": 0,
          "patching_rect": [256.0, 270.0, 100.0, 110.0],
          "setminmax": [0.0, 1.0],
          "setstyle": 5
        }
      },
      {
        "box": {
          "id": "obj-lbl-cent",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [372.0, 218.0, 95.0, 20.0],
          "text": "Centroid (0..1)"
        }
      },
      {
        "box": {
          "id": "obj-cent-num",
          "maxclass": "flonum",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", "bang"],
          "parameter_enable": 0,
          "patching_rect": [372.0, 240.0, 62.0, 22.0]
        }
      },
      {
        "box": {
          "id": "obj-cent-ms",
          "maxclass": "multislider",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", ""],
          "parameter_enable": 0,
          "patching_rect": [372.0, 270.0, 100.0, 110.0],
          "setminmax": [0.0, 1.0],
          "setstyle": 5
        }
      },
      {
        "box": {
          "id": "obj-lbl-energy",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [488.0, 218.0, 110.0, 20.0],
          "text": "Musical Energy"
        }
      },
      {
        "box": {
          "id": "obj-energy-num",
          "maxclass": "flonum",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", "bang"],
          "parameter_enable": 0,
          "patching_rect": [488.0, 240.0, 62.0, 22.0]
        }
      },
      {
        "box": {
          "id": "obj-energy-ms",
          "maxclass": "multislider",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", ""],
          "parameter_enable": 0,
          "patching_rect": [488.0, 270.0, 100.0, 110.0],
          "setminmax": [0.0, 1.0],
          "setstyle": 5
        }
      },
      {
        "box": {
          "id": "obj-lbl-ml",
          "maxclass": "comment",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [604.0, 218.0, 120.0, 20.0],
          "text": "ML Class (0..5)"
        }
      },
      {
        "box": {
          "id": "obj-ml-num",
          "maxclass": "number",
          "numinlets": 1,
          "numoutlets": 2,
          "outlettype": ["", "bang"],
          "parameter_enable": 0,
          "patching_rect": [604.0, 240.0, 62.0, 22.0]
        }
      },
      {
        "box": {
          "id": "obj-ctrl-lbl",
          "maxclass": "comment",
          "fontsize": 11.0,
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [450.0, 82.0, 340.0, 20.0],
          "text": "Remote Cue control (click to send /cue/next -> port 57120):"
        }
      },
      {
        "box": {
          "id": "obj-cue-next",
          "maxclass": "message",
          "numinlets": 2,
          "numoutlets": 1,
          "outlettype": [""],
          "patching_rect": [450.0, 106.0, 70.0, 22.0],
          "text": "/cue/next"
        }
      },
      {
        "box": {
          "id": "obj-cue-prev",
          "maxclass": "message",
          "numinlets": 2,
          "numoutlets": 1,
          "outlettype": [""],
          "patching_rect": [528.0, 106.0, 70.0, 22.0],
          "text": "/cue/prev"
        }
      },
      {
        "box": {
          "id": "obj-udpsend",
          "maxclass": "newobj",
          "numinlets": 1,
          "numoutlets": 0,
          "patching_rect": [450.0, 138.0, 155.0, 22.0],
          "text": "udpsend 127.0.0.1 57120"
        }
      }
    ],
    "lines": [
      { "patchline": { "source": ["obj-udp", 0], "destination": ["obj-route", 0] } },
      { "patchline": { "source": ["obj-udp", 0], "destination": ["obj-gate", 1] } },
      { "patchline": { "source": ["obj-print-tog", 0], "destination": ["obj-gate", 0] } },
      { "patchline": { "source": ["obj-gate", 0], "destination": ["obj-print", 0] } },
      { "patchline": { "source": ["obj-route", 0], "destination": ["obj-loud-num", 0] } },
      { "patchline": { "source": ["obj-route", 0], "destination": ["obj-loud-ms", 0] } },
      { "patchline": { "source": ["obj-route", 1], "destination": ["obj-onset-bang", 0] } },
      { "patchline": { "source": ["obj-route", 2], "destination": ["obj-pitch-num", 0] } },
      { "patchline": { "source": ["obj-route", 2], "destination": ["obj-pitch-ms", 0] } },
      { "patchline": { "source": ["obj-route", 3], "destination": ["obj-cent-num", 0] } },
      { "patchline": { "source": ["obj-route", 3], "destination": ["obj-cent-ms", 0] } },
      { "patchline": { "source": ["obj-route", 4], "destination": ["obj-energy-num", 0] } },
      { "patchline": { "source": ["obj-route", 4], "destination": ["obj-energy-ms", 0] } },
      { "patchline": { "source": ["obj-route", 5], "destination": ["obj-ml-num", 0] } },
      { "patchline": { "source": ["obj-cue-next", 0], "destination": ["obj-udpsend", 0] } },
      { "patchline": { "source": ["obj-cue-prev", 0], "destination": ["obj-udpsend", 0] } }
    ]
  }
}
