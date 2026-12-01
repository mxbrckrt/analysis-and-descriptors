# Changelog — `analysis-and-descriptors`

Toutes les évolutions notables de ce projet sont documentées ici.

## [0.0.4] - 2026-12-01
### Étape 3 — Conditionnement & Méta-descripteurs (`sclang`)
- Création de [`sc/engine/conditioning.scd`](sc/engine/conditioning.scd) (16 canaux × tous descripteurs scalaires) :
  - Plages perceptives par défaut alignées sur Data Knot (`dk_descriptor_ranges.json` : dB / MIDI).
  - Auto-calibration **Learn** par canal ou par descripteur : collecte bornée (avec filtrage du silence configurable) et calcul de quantiles interpolés (`p05` / `p95`) robustes aux outliers, export/import JSON-friendly (`exportCalibration` / `importCalibration`).
  - Normalisation `0.0–1.0` + courbes musicales (`\lin`, `\log`, `\exp`, `\inv` + `invert`) + scaling de sortie `[outMin, outMax]`.
  - Filtre **médian** configurable (`1..9` frames, défaut `5` sur le pitch) + **Sample & Hold conditionnel** sur le pitch (`pitchConfThresh` + gate optionnel).
  - Lissage exponentiel asymétrique (`smoothAttackMs` / `smoothReleaseMs`) indépendant du taux de rafraîchissement (`dt` réel).
  - Chemin stateless `conditionSnapshotValue` / `conditionSnapshotDict` pour normaliser les snapshots d'attaque sans perturber les lisseurs RT.
- Création de [`sc/engine/meta_descriptors.scd`](sc/engine/meta_descriptors.scd) :
  - Suiveur de vitesse / densité d'attaques inspiré de `dk.speed` : `onsetDensity` (evts/s sur fenêtre glissante avec décroissance douce au silence), `speed` (`0..1` slewed), `tempoBpm` / `tempoNorm` (médiane IOI), `speedSlope`, `speedVariance`, `speedDirection`, `timeSinceOnset`.
  - Statistiques glissantes de contrôleurs inspirées de `dk.controllers` (`normalized`, `mean`, `slope` par régression linéaire OLS, `variance`, `direction` à deadband) : `loudness` et `centroid` par défaut, extensible dynamiquement à tout descripteur (`trackController`).
  - Connecteur unifié `~adAttachAnalysisPipeline` reliant Couche 1 (`dsp_manager`) → Couche 2 (`conditioning` + `meta_descriptors`) avec callbacks `frame`, `onset`, `snapshot`.
- Ajout de la suite de tests [`sc/tests/test_conditioning_meta.scd`](sc/tests/test_conditioning_meta.scd) (tests unitaires déterministes + intégration live headless `scsynth`).
- Mise à jour de `ARCHITECTURE.md` (Étape 3 cochée).
- Vérification : tests unitaires + audio/OSC live via `sclang sc/tests/test_conditioning_meta.scd` (`PASS`, 27/27 assertions, exit code 0 ; flux live 3 Hz suivi à 181,3 BPM et 3,0 evts/s, 312 frames RT + 14 snapshots).

## [0.0.3] - 2026-12-01
### Étape 2 — Noyau DSP 16 canaux (`scsynth` + FluCoMa + portage `grainer.gendsp`)
- Nettoyage de l'ancienne extension `ChurchBell` (`x86_64`) dans `~/Library/Application Support/SuperCollider/Extensions/` : boot `scsynth` désormais 100 % propre (0 erreur `dlopen`).
- Création de [`sc/synthdefs/ad_synthdefs.scd`](sc/synthdefs/ad_synthdefs.scd) avec architecture modulaire en 5 blocs par canal (+ `\ad_test_source` pour tests headless reproductibles) :
  - `\ad_preproc` : sélection entrée hardware (`SoundIn`) ou bus interne de test, gain d'analyse dédié (dB), HPF bypassable, noise gate à hystérésis (`Schmidt.kr`).
  - `\ad_onset_loud` : `FluidLoudness` (dB, True Peak, dérivée) + 3 détecteurs d'attaque sélectionnables par canal : (0) portage fidèle de `grainer.gendsp` (suiveur asymétrique `slideAttackMs`/`slideDecayMs`, gain d'enveloppe séparé, `Schmidt.ar`), (1) `FluidAmpSlice`, (2) `FluidOnsetSlice` + verrouillage `antibisMs` et porte Bernoulli `proba` communs + déclenchement OSC immédiat `/ad/dsp/onset` et bus trigger `T2K.kr`.
  - `\ad_pitch` : `FluidPitch` en unités perceptives (MIDI + Hz + Confidence), double mode RT + Onset Snapshot (délai configurable `snapshotDelayMs`).
  - `\ad_spectral` : `FluidSpectralShape` (centroid, spread, skewness, kurtosis, 3 rolloffs 5 %/50 %/95 % façon Data Knot, flatness dB, crest dB, dérivées) + `FluidNoveltyFeature`, double mode RT + Onset Snapshot.
  - `\ad_mfcc_mel` : `FluidMFCC` (13 coeffs, `startCoeff: 1`) + `FluidMelBands` (16 bandes), double mode RT + Onset Snapshot (bypassé par défaut).
- Création de [`sc/engine/dsp_manager.scd`](sc/engine/dsp_manager.scd) : gestionnaire des 16 canaux indépendants (`1..16`), groupes/bus privés, **DSP Bypass granulaire** (`.run(false)` par canal en préservant l'état de bypass individuel des blocs lourds `\pitch`, `\spectral`, `\mfccMel`), routage automatique des paramètres, injection de sources de test internes et dispatch `SendReply` vers callbacks `sclang`.
- Ajout de la suite de vérification headless [`sc/tests/test_dsp_core.scd`](sc/tests/test_dsp_core.scd).
- Mise à jour de `ARCHITECTURE.md` (Étape 2 cochée).
- Vérification : test audio/OSC live headless via `sclang sc/tests/test_dsp_core.scd` (`PASS`, 19/19 assertions, exit code 0 ; CPU 1 canal = 0,3 %, 16 canaux Pitch+Spectral simultanés = ~26–32 %).

## [0.0.2] - 2026-12-01
### Étape 1 — Environnement SuperCollider & FluCoMa
- Installation de **FluCoMa v1.0.10** (`FluidCorpusManipulation`, binaire universel `arm64`/`x86_64`, 57 plugins `.scx`) dans `~/Library/Application Support/SuperCollider/Extensions/FluidCorpusManipulation` pour SuperCollider 3.13.0.
- Ajout du script de vérification headless [`sc/tests/test_env_flucoma.scd`](sc/tests/test_env_flucoma.scd) (signal synthétique 440 Hz silencieux en sortie, `numInputBusChannels = 16`, validation des 9 UGens clés : `FluidLoudness`, `FluidPitch`, `FluidSpectralShape`, `FluidAmpSlice`, `FluidOnsetSlice`, `FluidMFCC`, `FluidMelBands`, `FluidStats`, `FluidNoveltyFeature`).
- Notes d'environnement : le paquet officiel `FluCoMa-SC-Mac.dmg` fournit les plugins `scsynth` uniquement (pas de `_supernova.scx`), donc le moteur utilisera `scsynth` avec bypass DSP granulaire `.run(false)`.
- Mise à jour de `ARCHITECTURE.md` (Étape 1 cochée).
- Vérification : test audio/OSC live en mode headless via `sclang sc/tests/test_env_flucoma.scd` (`PASS`, exit code 0, `scsynth` 48 kHz / 16 entrées, pitch médian 69.09 MIDI pour 440 Hz, 5/5 onsets détectés).

## [0.0.1] - 2026-12-01
### Initialisation
- Création du dépôt local `analysis-and-descriptors` dans `/Users/max/Documents/__Taaaf/1-MaxMspPatches/Residences/analysis-and-descriptors`.
- Rédaction de `ARCHITECTURE.md` (pipeline DSP SuperCollider 16 canaux + FluCoMa + portage `grainer.gendsp`, méta-descripteurs inspirés de Data Knot, moteur Cuelist/Séquenceur JSON, architecture découplée pour UI HTML/WebSocket).
- Rédaction de `AGENTS.md` (invariants d'architecture, 16 canaux d'entrée, séparation moteur/UI, règles OSC/JSON, workflow Git local).
- Vérification : structure initiale et dépôt Git initialisé.
