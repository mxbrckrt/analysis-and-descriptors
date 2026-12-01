# Changelog — `analysis-and-descriptors`

Toutes les évolutions notables de ce projet sont documentées ici.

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
