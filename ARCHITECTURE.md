# `analysis-and-descriptors` — Architecture & Cahier des Charges

> **Auteur :** Max Bruckert  
> **Objectif :** Logiciel d'analyse audio temps réel multi-descripteurs, séquenceur de comportements par Cuelist et routeur OSC multi-destinations (vidéo, audio, lumière, contrôle de processus).

---

## 1. Vision & Principes Fondamentaux

Ce logiciel comble le vide entre les moteurs d'analyse audio bruts (FluCoMa, IRCAM) et les besoins concrets du live / spectacle / composition interactive :

1. **Un seul moteur d'analyse unifié** : suivi de hauteur, amplitude/enveloppe, détection d'attaques multi-algorithmes, descripteurs spectraux perceptifs (barycentre, dispersion, densité/flatness, rolloff, crête, flux, MFCC/Melbands) et méta-descripteurs temporels (densité d'événements, tendance, variance, direction).
2. **Conditionnement musical intégré** : calibration dynamique (*Learn* par quantiles), unités perceptives (dB, MIDI), filtrage différencié (médian pour le pitch, attack/release asymétrique, Sample & Hold conditionnel).
3. **Séquenceur / Cuelist intégré** : le logiciel agit comme une régie de flux. Chaque *Cue* (slot mémoire) décide quels descripteurs passent en OSC (gating), avec quels réglages de seuils/lissage/courbes, vers quelles cibles, avec transitions interpolées (`fadeTime`), messages *one-shot* et déclencheurs (manuel, MIDI/OSC, temporisé ou conditionnel par l'audio).
4. **Architecture strictement découplée (Headless Engine ↔ UI)** :
   - Le moteur audio/logique tourne dans **SuperCollider (`scsynth` + `sclang`)**.
   - Toute commande et télémétrie UI passe par un protocole **OSC interne** documenté.
   - L'interface graphique est prévue en **HTML / CSS / JS** (via un micro-bridge local WebSocket ↔ OSC), ce qui permet :
     - un rendu moderne, fluide (Canvas/SVG 60 fps) et aéré,
     - le contrôle depuis un navigateur local ou une tablette sur le réseau,
     - un futur packaging en application autonome distribuable (ex. Tauri/Electron embarquant le moteur), tout en laissant la porte ouverte à un panneau Qt minimal de secours dans `sclang`.

---

## 2. Stack Technique & Dépendances

- **Moteur DSP & Logique** : SuperCollider (`/Applications/supercollider/SuperCollider.app`)
  - `scsynth` : traitement audio temps réel multi-canaux, extraction de descripteurs et triggers.
  - `sclang` : conditionnement, méta-descripteurs, moteur de Cuelist/Séquenceur, sérialisation JSON, routage OSC externe et serveur OSC interne pour l'UI.
- **Extensions DSP SuperCollider** :
  - **FluCoMa** (`FluidAmpSlice`, `FluidOnsetSlice`, `FluidPitch`, `FluidSpectralShape`, `FluidLoudness`, `FluidMFCC`, `FluidMelBands`, `FluidStats`, `FluidNoveltyFeature`).
  - **SC3-plugins** (optionnel pour compléments : `Tartini`, `SensoryDissonance`, etc.).
- **Interface Graphique (Frontend)** :
  - **HTML / CSS / JS** (vanilla ou léger, zéro sur-ingénierie) + micro-bridge local **WebSocket ↔ OSC** (Python ou Node.js) pour communiquer avec `sclang`.
- **Format de sauvegarde** : **JSON** lisible et versionnable (projets, Cuelists, calibrations par source).

---

## 3. Inspirations & Références

- **Data Knot (FluCoMa / Rodrigo Constanzo)** :
  - Double mode d'analyse : **Continu (`RT`)** vs **Snapshot sur attaque (`Onset-Triggered`)**.
  - Unités perceptives par défaut (`loudness` & `flatness` en dB, `centroid`/`spread`/`rolloff`/`pitch` en MIDI).
  - Méta-descripteurs musicaux (`speed`, tempo, slope, variance, direction ; `controllers` : normalized, mean, slope, variance, direction).
  - Gate par niveau d'entrée et filtrage conditionnel.
- **Détecteur de transitoires zéro-latence (portage `grainer.gendsp`)** :
  - Suiveur d'enveloppe asymétrique (`slide_attack` / `slide_decay`) avec gain d'analyse dédié (indépendant du volume audio).
  - Schmitt trigger sur seuil absolu + verrouillage **`antibis`** (lockout en ms) + porte stochastique **`proba`** (Bernoulli 0–100 %).

---

## 4. Pipeline Fonctionnel (4 Couches — 16 Tranches ← jusqu'à 128 Entrées Physiques)

Le système gère **16 tranches d'analyse indépendantes** (`ch 1..16`), chacune pouvant patcher librement **n'importe quelle entrée physique de 1 à 128** (ex. 18 entrées Fireface UCX, 64 entrées Dante Virtual Soundcard, 128 MADI) ou utiliser son propre **lecteur de simulation audio silencieux** (`audio_samples/`), avec activation sélective par Cue pour maîtriser la charge CPU.

```text
[ Entrées Audio (16 canaux indépendants : ch1..ch16) ]
              │
              ▼
┌──────────────────────────────────────────────────────────┐
│ 1. MOTEUR DSP (scsynth / supernova — 16 instances)       │
│  - Allocation modulaire : 1 SynthDef d'analyse / canal   │
│    (activation DSP par canal + par bloc lourd : Pitch,   │
│    SpectralShape, MFCC/MelBands pour maîtriser le CPU    │
│    sur 16 canaux simultanés ; option ParGroup/supernova) │
│  - Pré-traitement : Gain d'analyse, HPF (40-80 Hz), Gate │
│  - 3 détecteurs d'attaque sélectionnables par canal/Cue :│
│      (a) Envelope Threshold (portage grainer.gendsp)     │
│      (b) FluidAmpSlice (différentiel, robuste au sustain)│
│      (c) FluidOnsetSlice (spectral, notes legato/timbre) │
│    + antibis (lockout ms) & proba (Bernoulli) communs    │
│  - Analyseurs FluCoMa (double mode RT + Onset snapshot) :│
│      Loudness (dB, Peak)                                 │
│      Pitch (MIDI + Hz + Confidence)                      │
│      SpectralShape (Centroid, Spread, Skewness, Kurtosis,│
│        Rolloff Low/Mid/High, Flatness dB, Crest dB)      │
│      Flux spectral / Novelty / MFCC / MelBands (opt.)    │
│  - Envoi interne scsynth -> sclang :                     │
│      SendReply (taux fixe ex. 50-100 Hz) pour continu    │
│      SendTrig / SendReply immédiat pour attaques/onsets  │
└──────────────────────────────────────────────────────────┘
              │
              ▼
┌──────────────────────────────────────────────────────────┐
│ 2. CONDITIONNEMENT & MÉTA-DESCRIPTEURS (sclang)          │
│  - Auto-calibration "Learn" (quantiles p05/p95 -> 0..1)  │
│  - Normalisation + courbes (lin / log / exp / inv)       │
│  - Filtre médian (3-7 frames) + S&H conditionnel (pitch) │
│  - Lissage asymétrique (attack / release ms)             │
│  - Méta-descripteurs glissants (fenêtre configurable) :  │
│      Onset Speed / Densité (evts/s), Tempo, Slope,       │
│      Variance, Direction                                 │
│      Controllers (mean, slope, variance, direction)      │
└──────────────────────────────────────────────────────────┘
              │
              ▼
┌──────────────────────────────────────────────────────────┐
│ 3. MOTEUR CUELIST, SÉQUENCEUR & OSC (sclang)             │
│  - Slots mémoire (Cues) stockés en JSON                  │
│  - Séparation stricte :                                  │
│      * OSC Gate (instantané, DSP reste chaud)            │
│      * DSP Bypass (optionnel pour modules lourds)        │
│  - Par Cue :                                             │
│      * Gates OSC par canal et par descripteur            │
│      * Overrides de seuils, lissage, scaling, plages     │
│      * Matrice de routage -> Cibles (IP:Port) & adresses │
│      * Throttling / Rate-limiting par cible (ex. 30/60Hz)│
│        (triggers d'attaque envoyés hors décimation)      │
│      * Deadband "send on change" (anti-saturation OSC)   │
│      * Transitions interpolées (fadeTime en secondes)    │
│      * Messages OSC "one-shot" émis au rappel de la Cue  │
│  - Déclencheurs de séquenceur :                          │
│      * Manuel (UI / clavier)                             │
│      * Externe (OSC /cue/go, /cue/next, /cue/prev, MIDI) │
│      * Auto-follow temporisé (délai en secondes)         │
│      * Conditionnel audio (ex. densité > 0.8 pendant 1s) │
└──────────────────────────────────────────────────────────┘
              │  OSC interne <-> WebSocket
              ▼
┌──────────────────────────────────────────────────────────┐
│ 4. INTERFACE GRAPHIQUE (HTML / CSS / JS)                 │
│  - Bandeau Cuelist (liste, Go/Prev/Next, Fade, Save/Load)│
│  - Vue globale 16 canaux (bargraphes niveau/activité,    │
│    noms de sources, statut DSP/OSC Gate par canal)       │
│  - Vue Focus Canal (courbes temps réel, Learn, boutons   │
│    OSC Gate par descripteur, moniteur OSC sortant)       │
│  - Inspecteur de Cue (matrice 16ch, mapping, cibles)     │
└──────────────────────────────────────────────────────────┘
```

---

## 5. Structure de Dossiers Prévue

```text
analysis-and-descriptors/
├── AGENTS.md               # Règles et contexte pour agents IA
├── ARCHITECTURE.md         # Ce document (spécification & roadmap)
├── CHANGELOG.md            # Journal incrémental des modifications
├── sc/                     # Code SuperCollider (moteur headless)
│   ├── main.scd            # Point d'entrée de lancement
│   ├── synthdefs/          # SynthDefs DSP (pré-traitement, onsets, FluCoMa)
│   ├── engine/             # Conditionnement, méta-descripteurs, Cuelist, OSC
│   └── tests/              # Scripts de test unitaire / audio simulé
├── ui/                     # Interface Web HTML / CSS / JS + micro-bridge WS<->OSC
│   ├── bridge/             # Serveur local WebSocket <-> OSC
│   └── web/                # Frontend HTML/CSS/JS
├── cues/                   # Exemples et presets de Cuelists (.json)
└── docs/                   # Spécification du protocole OSC interne & schémas JSON
```

---

## 6. Feuille de Route (Ordre d'Exécution)

- [x] **Étape 0 — Init & Migration** : Création du repo local `analysis-and-descriptors`, `ARCHITECTURE.md`, `AGENTS.md`, `CHANGELOG.md`.
- [x] **Étape 1 — Environnement SuperCollider** : Installer FluCoMa pour SuperCollider dans `~/Library/Application Support/SuperCollider/Extensions/`, vérifier la compilation et le boot `scsynth` + `sclang`.
- [x] **Étape 2 — Noyau DSP (`scsynth`)** : Pré-traitement, 3 détecteurs d'attaque (Grainer Env + `FluidAmpSlice` + `FluidOnsetSlice` avec `antibis`/`proba`), descripteurs FluCoMa en unités perceptives, mode RT + Onset snapshot.
- [x] **Étape 3 — Conditionnement & Méta-descripteurs (`sclang`)** : Auto-calibration (*Learn*), normalisation/courbes, médian + S&H pitch, méta-descripteurs (`speed`, `mean`, `slope`, `variance`, `direction`).
- [x] **Étape 4 — Moteur Cuelist, Séquenceur & Routeur OSC (`sclang`)** : Schéma JSON des Cues, Gates OSC, deadband, rate-limiting, fades, messages *one-shot*, triggers manuels/OSC/MIDI/timer/audio.
- [x] **Étape 5 — Interface HTML + Bridge WebSocket↔OSC** : Protocole OSC interne documenté (`docs/osc-protocol.md`), bridge local léger, UI web réactive (Cuelist séquentiel D::Light, monitoring temps réel, inspecteur de Cue, méta-descripteurs musicaux v2, classifieur ML de timbres optionnel, simulation 16 tranches en parallèle).
- [x] **Étape 6 — Préparation Release & Validation Live** : Suite E2E isolée complète (53 vérifications live incluant audio réel, ML, rappel/interpolation Étapes 1–5 et simulation multi-tranches), documentation FR/EN complète, configuration machine isolée (`config/machine.example.json`) et workflow Git `main` / `dev`.
