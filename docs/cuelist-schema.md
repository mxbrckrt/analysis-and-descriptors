# Spécification du Schéma JSON des Cuelists (`schemaVersion: 1`)

Tout fichier `.json` dans `cues/` doit inclure `"schemaVersion": 1` à la racine et passer `python3 -m json.tool <file> > /dev/null`.

## 1. Structure Racine

| Champ | Type | Requis | Description |
| :--- | :--- | :---: | :--- |
| `schemaVersion` | Integer | Oui | Version du schéma (`1`). |
| `name` | String | Non | Nom du projet / spectacle (défaut `"Untitled"`). |
| `targets` | Array\<Target\> | Non | Liste des destinations OSC externes nommées. |
| `channels` | Object | Non | Métadonnées, source d'entrée et calibrations par canal (`"1"`..`"16"`). |
| `routes` | Array\<Route\> | Non | Matrice de routage descripteur/canal → cible + adresse OSC. |
| `cues` | Array\<Cue\> | Oui | Liste ordonnée des Cues du séquenceur. |

## 2. Objet `Target` (Destination OSC)

```json
{
  "id": "video",
  "host": "127.0.0.1",
  "port": 9000,
  "maxRateHz": 60,
  "defaultDeadband": 0.002,
  "enabled": true
}
```

- `maxRateHz` : limite de débit continu par route vers cette cible (ex. 30–60 Hz vidéo/lumière, 100 Hz audio). Contournée par les triggers d'attaque, snapshots et *one-shots*.
- `defaultDeadband` : seuil minimal de variation (`send on change`) pour les scalaires continus.

## 3. Objet `Route` (Matrice de Routage)

```json
{
  "id": "ch1_loud_video",
  "ch": 1,
  "source": "loudnessDb",
  "mode": "rt",
  "target": "video",
  "address": "/video/ch1/loudness",
  "gate": false,
  "raw": false,
  "outMin": 0.0,
  "outMax": 1.0,
  "deadband": 0.002
}
```

- `ch` : canal logique `1..16`.
- `mode` : `"rt"` (continu, soumis au rate-limit + deadband), `"snapshot"` (valeur figée à l'attaque, priorité immédiate), ou `"onset"` (impulsion d'attaque immédiate).
- `source` :
  - Descripteurs conditionnés : `loudnessDb`, `truePeakDb`, `loudnessDeriv`, `grainerEnv`, `rmsDb`, `peakDb`, `gateOpen`, `pitchMidi`, `pitchHz`, `pitchConf`, `centroid`, `spread`, `skewness`, `kurtosis`, `rolloffLow`, `rolloffMid`, `rolloffHigh`, `flatness`, `crest`, `novelty`, `centroidDeriv`, `flatnessDeriv`.
  - Vecteurs : `mfcc` (13), `mel` (16).
  - Méta-descripteurs `speed` & musicaux v2 : `onsetDensity`, `speed`, `tempoBpm`, `tempoNorm`, `speedSlope`, `speedVariance`, `speedDirection`, `timeSinceOnset`, `musicalEnergy`, `phraseActive`, `phraseDuration`, `silenceDuration`, `dutyCycle`, `rhythmicRegularity`, `melodicContour`, `pitchRange`, `pitchStability`, `tonality`, `timbreFlux`.
  - Méta-descripteurs d'ensemble : `ensembleVoices`, `ensembleEnergy`, `ensembleDensity`.
  - Méta-descripteurs `controllers` : `<ctrl>_normalized`, `<ctrl>_mean`, `<ctrl>_slope`, `<ctrl>_variance`, `<ctrl>_direction` (défaut `loudness_*` et `centroid_*`).
  - Classification de timbres ML : `mlClass` (index `0..N-1`), `mlConf` (`0..1`), `mlProbs` (vecteur), `mlProb0`..`mlProb5`.
  - Événements : `onset` (`[1]`) ou `onset_detail` (`[1, loudnessDb, grainerEnv]`).
- `gate` : **OSC Gate** booléen (instantané, zéro latence de réveil, le DSP reste chaud).
- `raw` : `false` (défaut : valeur conditionnée `0..1` rescalée sur `[outMin, outMax]`) ou `true` (unité perceptive brute dB/MIDI).

## 4. Objet `Cue`

```json
{
  "id": "cue_2_groove",
  "name": "Groove — Suivi Rythmique",
  "fadeTime": 1.2,
  "dsp": {
    "activeChannels": [1, 2],
    "blocks": {
      "1": { "pitch": true, "spectral": true, "mfccMel": false },
      "2": { "pitch": false, "spectral": true, "mfccMel": false }
    }
  },
  "gates": {
    "ch1_loud_video": true,
    "ch1_onset_video": true,
    "ch1_pitch_snap": true
  },
  "routeOverrides": {
    "ch1_loud_video": { "outMin": 0.1, "outMax": 1.0 }
  },
  "dspParams": {
    "1": { "onsetMode": 0, "grainerThresh": 35.0, "antibisMs": 140.0 }
  },
  "conditioningOverrides": {
    "1": {
      "loudnessDb": { "smoothAttackMs": 10.0, "smoothReleaseMs": 120.0, "curve": "lin" }
    }
  },
  "oneShots": [
    { "target": "video", "address": "/scene/load", "args": [2] }
  ],
  "autoFollowSec": null,
  "autoFollowTarget": null,
  "audioTriggers": [
    {
      "id": "to_climax",
      "ch": 1,
      "metric": "speed",
      "op": ">",
      "threshold": 0.7,
      "holdSec": 0.8,
      "targetCue": "cue_3_climax",
      "cooldownSec": 2.0,
      "oneShot": true
    }
  ],
  "midiTrigger": { "type": "noteOn", "note": 61, "chan": null }
}
```

- **Persistance par canal (`channels["1".."16"]`)** : chaque canal peut sauvegarder `name`, `active`, `hwBus`, `pitchConfThresh`, `calibration` (bornes `inMin/inMax`, courbes, médian et lissage issus de *Learn*), `metaCfg` (fenêtres, slew, seuil/maintien de phrasé) et `mlModel` (classes nommées + exemplaires compacts 17-D ré-entraînés automatiquement au chargement).
- **Rappel & Interpolation par Cue (`fadeTime`)** : chaque Cue capture les Étapes 1 à 5 (`dsp.activeChannels`, `dsp.hwBuses`, `dsp.analyses`, `dsp.blocks`, `dspParams`, `conditioningOverrides`, `metaOverrides`, `gates`, `routeOverrides`, `oneShots`, `audioTriggers`). Les paramètres numériques sont interpolés linéairement à 30 Hz sur `fadeTime` ; les paramètres discrets (`onsetMode`, `curve`, `gates`, `dsp`, `oneShots`) s'appliquent instantanément au rappel.

## 5. Commandes OSC Externes du Séquenceur

Port par défaut : `NetAddr.langPort` (`57120`, configurable via `enableOscControl(port)`).

| Adresse OSC | Arguments | Effet |
| :--- | :--- | :--- |
| `/cue/go` | `<id_or_index> [fadeTime]` | Rappelle la Cue par ID (String) ou index 0-based (Int). |
| `/cue/next` | `[fadeTime]` | Cue suivante. |
| `/cue/prev` | `[fadeTime]` | Cue précédente. |
| `/cue/stop` | — | Annule fades, auto-follow et triggers audio actifs. |
| `/gate` | `<routeId> <0\|1>` | Ouvre/ferme instantanément un OSC Gate. |
| `/dsp/channel` | `<ch 1..16> <0\|1>` | Active/bypass le DSP d'un canal entier. |
| `/dsp/block` | `<ch 1..16> <pitch\|spectral\|mfccMel> <0\|1>` | Active/bypass un bloc DSP lourd. |
