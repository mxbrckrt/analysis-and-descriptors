# Protocole OSC Interne (Moteur `sclang` ↔ Bridge WebSocket ↔ Interface Web)

> **Invariant d'architecture** : Toute la logique DSP, conditionnement, Cuelist et routage OSC externe vit exclusivement dans SuperCollider (`sc/`). Le bridge (`ui/bridge/ws_osc_bridge.py`) est un traducteur binaire OSC ↔ JSON WebSocket sans état, et l'interface (`ui/web/`) n'est qu'une vue réactive pilotant le moteur par commandes OSC internes.

---

## 1. Ports Réseau (Défauts Configurables)

| Service | Protocole | Port par défaut | Rôle |
| :--- | :--- | :---: | :--- |
| Moteur `sclang` (contrôle show externe) | UDP OSC | `57120` | Commandes show externes (`/cue/go`, `/cue/next`, etc.) |
| Moteur `sclang` (serveur UI interne) | UDP OSC | `57121` | Réception des commandes `/ui/cmd/*` depuis le bridge |
| Bridge WebSocket ↔ OSC (écoute `sclang`) | UDP OSC | `57122` | Réception de la télémétrie & états `/ui/*` depuis `sclang` |
| Bridge WebSocket ↔ OSC (HTTP + WS) | TCP HTTP/WS | `8080` | Sert `ui/web/` (`GET /`) et le flux WebSocket (`ws://<host>:8080/ws`) |

### Format JSON sur WebSocket (Browser ↔ Bridge)

```json
{
  "address": "/ui/cmd/cue/go",
  "args": ["cue_2_active", -1]
}
```

---

## 2. Commandes : UI → `sclang` (UDP `57121`)

| Adresse OSC | Arguments | Effet côté moteur `sclang` |
| :--- | :--- | :--- |
| `/ui/cmd/sync` | *(aucun)* | Demande un snapshot complet de l'état moteur (`/ui/state/snapshot`). |
| `/ui/cmd/focus` | `[ch: int 1..16]` | Définit le canal focalisé pour la télémétrie détaillée 30 Hz. |
| `/ui/cmd/cue/go` | `[idOrIdx: str\|int, fadeSec: float]` | Rappelle la Cue (`fadeSec < 0` utilise le `fadeTime` de la Cue). |
| `/ui/cmd/cue/next` | `[fadeSec: float]` | Cue suivante (`fadeSec < 0` = défaut Cue). |
| `/ui/cmd/cue/prev` | `[fadeSec: float]` | Cue précédente. |
| `/ui/cmd/cue/stop` | *(aucun)* | Arrête fades, auto-follow et triggers audio en cours. |
| `/ui/cmd/cuelist/save` | `[pathOrFile: str]` | Sauvegarde la Cuelist JSON v1 (nom relatif dans `cues/` ou chemin absolu). |
| `/ui/cmd/cuelist/load` | `[pathOrFile: str]` | Charge une Cuelist JSON v1 depuis `cues/` (ou chemin absolu). |
| `/ui/cmd/cuelist/list` | *(aucun)* | Liste les fichiers `.json` de `cues/` et renvoie `/ui/cuelist/files`. |
| `/ui/cmd/cuelist/clear` | *(aucun)* | Vide la Cuelist courante (`Nouveau Projet`, 0 Cue). |
| `/ui/cmd/cue/capture_full` | `[idOrIdx]` | Mémorise l'état complet (tranches actives, analyses cochées, paramètres DSP et OSC Gates) dans la Cue. |
| `/ui/cmd/channel/hwbus` | `[ch: int 1..16, hwIn: int 1..128]` | Assigne l'entrée physique (carte son / Dante / MADI `1..128`) de la tranche `ch`. |
| `/ui/cmd/channel/analysis` | `[ch: int, key: str, enabled: 0\|1]` | Active/désactive une analyse (`loudness`, `onset`, `pitch`, `spectral`, `mfccMel`, `meta`, `ml`) sur la tranche `ch` (bypass DSP automatique des blocs lourds ; `ml` active `mfccMel` + `spectral`). |
| `/ui/cmd/gate` | `[routeId: str, open: int 0\|1]` | Ouvre/ferme instantanément un **OSC Gate** (0 ms, DSP chaud). |
| `/ui/cmd/route/range` | `[routeId: str, outMin: float, outMax: float]` | Met à jour la plage de sortie d'une route OSC. |
| `/ui/cmd/target/enable` | `[targetId: str, enabled: int 0\|1]` | Active/désactive une destination OSC externe. |
| `/ui/cmd/target/upsert` | `[jsonStr: str]` | Crée ou modifie dynamiquement une destination OSC (`id`, `appPreset`, `host`, `port`, `maxRateHz`, `defaultDeadband`, `enabled`). |
| `/ui/cmd/target/delete` | `[targetId: str]` | Supprime une destination OSC. |
| `/ui/cmd/route/upsert` | `[jsonStr: str]` | Crée ou modifie dynamiquement une route OSC (`id`, `ch`, `source`, `mode`, `target`, `address`, `outMin`, `outMax`, `raw`, `gate`). |
| `/ui/cmd/route/delete` | `[routeId: str]` | Supprime une route OSC. |
| `/ui/cmd/cue/add` | `[jsonStr: str]` | Crée une nouvelle Cue (capture automatiquement les Gates OSC courants si `gates` est omis). |
| `/ui/cmd/cue/edit` | `[idOrIdx, jsonPatch: str]` | Met à jour les métadonnées d'une Cue (`name`, `fadeTime`, `autoFollowSec`, `autoFollowTarget`, `oneShots`, `audioTriggers`, `midiTrigger`). |
| `/ui/cmd/cue/move` | `[fromIdx: int, toIdx: int]` | Réordonne une Cue dans la Cuelist tout en préservant le suivi de la Cue active. |
| `/ui/cmd/cue/duplicate` | `[idOrIdx]` | Duplique en profondeur une Cue juste après sa position actuelle. |
| `/ui/cmd/cue/update_gates` | `[idOrIdx]` | Mémorise l'état actuel des Gates OSC dans la Cue indiquée. |
| `/ui/cmd/cue/delete` | `[idOrIdx]` | Supprime une Cue de la Cuelist. |
| `/ui/cmd/cond/get` | `[ch: int 1..16]` | Demande la configuration de conditionnement du canal (`/ui/cond/state`). |
| `/ui/cmd/cond/set` | `[ch: int, descKey: str, jsonPatch: str]` | Modifie les paramètres de conditionnement d'un descripteur (`curve`, `invert`, `smoothAttackMs`, `smoothReleaseMs`, `medianSize`) ou du canal (`descKey="_channel"`, `pitchConfThresh`). |
| `/ui/cmd/meta/set` | `[ch: int, jsonPatch: str]` | Configure les méta-descripteurs du canal (`densityWindowSec`, `maxDensityHz`, `slewMs`, `history`, `ctrlWindowSize`). |
| `/ui/cmd/osc/ping` | `[targetId?: str]` | Envoie un paquet OSC de test `/ad/ping 1` vers la destination indiquée (ou première cible active) et l'affiche dans le moniteur OSC. |
| `/ui/cmd/system/shutdown` | *(aucun)* | Arrête proprement `scsynth`, `sclang` et le bridge WebSocket (émet `/ui/system/goodbye`). |
| `/ui/cmd/dsp/channel` | `[ch: int 1..16, active: int 0\|1]` | Active ou bypass le groupe DSP complet du canal. |
| `/ui/cmd/dsp/block` | `[ch: int 1..16, block: str, active: int 0\|1]` | Active/bypass un bloc lourd (`pitch`, `spectral`, `mfccMel`). |
| `/ui/cmd/dsp/param` | `[ch: int 1..16, param: str, val: float\|int]` | Modifie un paramètre DSP en temps réel (`analysisGainDb`, `hpfFreq`, `gateThreshDb`, `onsetMode`, `grainerThresh`, `grainerGain`, `antibisMs`, `proba`, `specThresh`, etc.). |
| `/ui/cmd/channel/name` | `[ch: int 1..16, name: str]` | Renomme la source audio du canal. |
| `/ui/cmd/learn/start` | `[ch: int 1..16]` | Démarre l'auto-calibration *Learn* (quantiles `p05`/`p95`) sur le canal. |
| `/ui/cmd/learn/stop` | `[ch: int 1..16, apply: int 0\|1]` | Arrête *Learn* et applique (si `apply=1`) les bornes calibrées. |
| `/ui/cmd/learn/reset` | `[ch: int 1..16]` | Réinitialise la calibration du canal aux plages perceptives par défaut. |
| `/ui/cmd/test/source` | `[ch: int, enable: int 0\|1, mode: int 0..3, freq: float, rate: float]` | Active/coupe le générateur de test interne silencieux sur le canal `ch`. |
| `/ui/cmd/test/files` | *(aucun)* | Liste les fichiers `.wav`/`.aif`/`.aiff` dans `audio_samples/` et renvoie `/ui/test/files`. |
| `/ui/cmd/test/file` | `[ch: int, enable: int 0\|1, filenameOrPath: str]` | Lit en boucle silencieuse un fichier audio dans le bus d'analyse interne de la tranche `ch`. |
| `/ui/cmd/test/stop_all` | *(aucun)* | Coupe tous les lecteurs de test/simulation sur les 16 tranches et rétablit les entrées physiques. |
| `/ui/cmd/osc/mute` | `[muted: int 0\|1]` | Coupe-circuit maître : suspend/reprend tous les envois OSC sortants sans toucher aux Gates ni aux Cues. |
| `/ui/cmd/midi/scan` | *(aucun)* | Initialise/connecte le MIDI et renvoie la liste des périphériques d'entrée (`/ui/midi/sources`). |
| `/ui/cmd/midi/learn` | `[cueIdxOrNeg1: int]` | Arme (`>= 0`) ou annule (`-1`) le *MIDI Learn* (`Note On`, `CC >= 64`, `Program Change`) sur la Cue indiquée. |
| `/ui/cmd/midi/set_device` | `[deviceNameOrEmpty: str]` | Filtre matériel MIDI (via `srcID` CoreMIDI) pour n'écouter qu'un périphérique précis, sauvegardé dans `config/machine.json`. |
| `/ui/cmd/midi/learn_transport` | `[actionStr: str]` | Arme le *MIDI Learn* pour le transport Cuelist (`go`, `goback`, `stepNext`, `stepPrev`, `stop`, `muteOsc` ; `""` annule), sauvegardé dans `config/machine.json`. |
| `/ui/cmd/midi/set_transport` | `[actionStr: str, jsonOrEmpty: str]` | Définit ou désaffecte (`""`) une commande MIDI de transport dans `config/machine.json`. |
| `/ui/cmd/midi/set_transport_mode` | `[actionStr: str, "latch"\|"toggle"]` | Bascule le comportement `Latch` (front montant / appui) ou `Toggle` (chaque bascule `0 ↔ 127`) d'une commande MIDI de transport. |
| `/ui/cmd/midi/clear_all_transport` | *(aucun)* | Désaffecte toutes les commandes MIDI de transport dans `config/machine.json`. |
| `/ui/cmd/machine/scan` | *(aucun)* | Scanne les périphériques CoreAudio (`inDevices`/`outDevices`) et interfaces réseau macOS, renvoie `/ui/machine/info`. |
| `/ui/cmd/machine/apply_audio` | `[jsonStr: str]` | Sauve la section `audio` dans `config/machine.json` (hors Cues) et redémarre proprement `scsynth` en restaurant la Cue active. |
| `/ui/cmd/machine/apply_network` | `[jsonStr: str]` | Sauve la section `network` dans `config/machine.json` (hors Cues) et applique à chaud les overrides IP/ports OSC sans coupure audio. |
| `/ui/cmd/ml/get` | `[ch: int 1..16]` | Demande l'état du classifieur ML de la tranche (`/ui/ml/state`). |
| `/ui/cmd/ml/add_class` | `[ch: int, name?: str]` | Ajoute une classe de timbre/mode de jeu (2 à 6 classes max). |
| `/ui/cmd/ml/rename` | `[ch: int, classIdx: int, name: str]` | Renomme une classe ML. |
| `/ui/cmd/ml/remove_class` | `[ch: int, classIdx: int]` | Supprime une classe ML (minimum 2 conservées). |
| `/ui/cmd/ml/clear_class` | `[ch: int, classIdx: int]` | Efface les trames enregistrées pour une classe ML. |
| `/ui/cmd/ml/rec` | `[ch: int, classIdxOrNeg1: int]` | Démarre (`>= 0`) ou arrête (`-1`) la collecte d'exemples sur une classe. |
| `/ui/cmd/ml/train` | `[ch: int]` | Entraîne le modèle k-NN pondéré RBF (17-D : 13 MFCC + 4 Spectral). |
| `/ui/cmd/ml/config` | `[ch: int, jsonPatch: str]` | Règle `minLoudDb`, `smoothFrames` et `kNeighbors`. |
| `/ui/cmd/ml/reset` | `[ch: int]` | Réinitialise le classifieur ML de la tranche. |

---

## 3. États & Télémétrie : `sclang` → UI (UDP `57122`)

| Adresse OSC | Cadence | Arguments | Description |
| :--- | :--- | :--- | :--- |
| `/ui/state/snapshot` | Sur changement + `/sync` | `[jsonStr: str]` | Snapshot JSON complet faisant foi (`projectName`, `currentCueIndex`, `currentCueId`, `focusCh`, `cues`, `targets`, `routes`, `channels`, `cpuAvg`, `sampleRate`, `oscStats`). |
| `/ui/telem/overview` | ~20 Hz | `[cpuAvg, ch1RmsDb, ch1LoudNorm, ch1Gate, ..., ch16RmsDb, ch16LoudNorm, ch16Gate]` (49 floats) | Bargraphes temps réel des 16 canaux + charge CPU `scsynth`. |
| `/ui/telem/focus` | ~30 Hz | `[ch, loudDb, loudNorm, grainerEnv, pitchMidi, pitchNorm, pitchConf, pitchHeld, centMidi, centNorm, flatDb, flatNorm, noveltyNorm, speed, onsetDensity, tempoBpm, loudMean, loudSlope, centMean, centSlope]` (20 valeurs) | Courbes et métriques détaillées du canal focalisé. |
| `/ui/telem/onset` | Immédiat | `[ch, onsetMode, loudDb, grainerEnv]` | Impulsion d'attaque instantanée (LED + marqueur oscilloscope). |
| `/ui/telem/mfcc` | 15 Hz (si `mfccMel` ON) | `[ch, m1..m13, mel1..mel16]` (30 floats) | Vecteurs temps réel 13 MFCC + 16 Bandes Mel pour le graphe en barres. |
| `/ui/test/files` | Sur `/sync` + `/test/files` | `[jsonArray: str]` | Liste triée des fichiers `.wav`/`.aif`/`.aiff` disponibles dans `audio_samples/`. |
| `/ui/osc/log` | Événementiel (capé 30/s) | `[targetId: str, address: str, kind: str, argsStr: str]` | Moniteur OSC sortant en direct (`rt`, `onset`, `snapshot`, `oneshot`). |
| `/ui/notify` | Sur action | `[level: str, message: str]` | Notification de statut (`info`, `ok`, `warn`, `error`). |
| `/ui/machine/info` | Sur `/sync` + `/machine/scan` | `[jsonStr: str]` | Configuration machine locale (`config/machine.json`) + listes live CoreAudio (`inDevices`, `outDevices`) et interfaces réseau (`networkInterfaces`). |
| `/ui/cuelist/files` | Sur `/sync` + `/cuelist/list` | `[jsonArray: str]` | Liste triée des fichiers `.json` disponibles dans `cues/`. |
| `/ui/telem/udp` | 2 Hz | `[totalMsgPerSec: int, perTargetJson: str]` | Débit UDP OSC sortant temps réel total et par destination. |
| `/ui/telem/fade` | 30 Hz pendant fade | `[cueIdx: int, progress01: float]` | Progression `0.0..1.0` du fade en cours sur la Cue active. |
| `/ui/cond/state` | Sur `/sync`, `/focus`, `/cond/*`, Learn | `[ch: int, jsonStr: str]` | Calibration `[inMin, inMax]`, courbes, lissage, médian, seuil S&H Pitch et réglages `metaCfg` du canal `ch`. |
| `/ui/telem/meta` | 15 Hz (si `meta` ON) | `[ch, musicalEnergy, phraseActive, phraseDuration, silenceDuration, dutyCycle, rhythmicRegularity, melodicContour, pitchRange, pitchStability, tonality, timbreFlux, ensembleVoices, ensembleEnergy, ensembleDensity, activeCount]` | Méta-descripteurs musicaux & d'ensemble en temps réel. |
| `/ui/ml/state` | Sur `/sync`, `/focus`, `/ml/*` | `[ch: int, jsonStr: str]` | Classes nommées, compteurs de trames, statut `trained`, `recordingClassIdx` et hyperparamètres ML du canal `ch`. |
| `/ui/telem/ml` | 15 Hz (si `ml` ON) | `[ch, trained, classIdx, className, conf, p0..p5]` | Classe gagnante, confiance et probabilités continues temps réel. |
| `/ui/telem/ext_ctrl` | Sur événement | `[kind: str, detail: str]` | Activité de commande externe reçue (`osc` port 57120 ou `midi`). |
| `/ui/midi/learned` | Sur capture MIDI Learn | `[cueIdx: int, triggerJson: str]` | Confirme la capture d'un déclencheur MIDI (`noteOn`, `cc`, `program`) sur une Cue. |
| `/ui/midi/sources` | Sur `/midi/scan` | `[jsonArray: str]` | Liste des périphériques d'entrée MIDI détectés. |
| `/ui/system/goodbye` | Sur `/system/shutdown` | `[message: str]` | Confirme à l'UI l'arrêt propre du moteur et du bridge. |
