# Recettes & Usages Musicaux — `analysis-and-descriptors`

> **Objectif :** Aller droit au but en répétition ou sur scène. Ce guide regroupe les **6 profils d'instruments** (accessibles en 1 clic à l'Étape 1 de chaque tranche) et des **recettes concrètes** pour transformer une source musicale en contrôles OSC fiables (vidéo, lumière, synthèse).

---

## Règle d'or en 30 secondes (avant chaque filage)

1. **Choisir un profil d'instrument** à l'Étape 1 (`Profil d'instrument (Preset)`) → pré-règle filtres, Gate, analyses ON/OFF, algorithmes Onset/Pitch, seuils de phrasé et classes ML de départ.
2. **Calibrer la dynamique de la salle** : faire jouer le musicien 4–5 secondes du *pp* au *ff* puis cliquer **`● Learn`** (Étape 4) → calibre automatiquement `0.0 – 1.0` (quantiles `p05 / p95`).
3. **Mémoriser** dans une Cue (`+ Nouvelle Cue` ou `Mémoriser État`).

> Un profil n'est jamais une boîte noire : chaque paramètre reste librement modifiable et ne touche jamais à vos routes OSC ni aux modèles ML déjà entraînés.

---

## Vue d'ensemble des 6 Profils d'Instruments

| Profil | Coupe-bas / Gate | Analyses ON | Onset & Pitch | Descripteurs OSC vedettes |
|---|---|---|---|---|
| **🎤 Voix** | HPF 85 Hz · LPF OFF · Gate -62 dB | Loud · Onset · Pitch · Spec · Meta | `FluidOnsetSlice` (80 ms) · `SC Pitch` (75–1200 Hz) | `tonality`, `mlProb0..2`, `pitchMidi`, `phraseActive` |
| **🎻 Cordes frottées** | HPF 50 Hz · Gate -68 dB | Loud · Onset · Pitch · Spec · Meta | `FluidOnsetSlice` (120 ms) · `YinFFT` (55–2500 Hz) | `musicalEnergy`, `centroid`, `pitchMidi`, `mlClass` |
| **🥁 Percussions** | HPF 35 Hz · Gate -60 dB | Loud · Onset · Spec · Meta *(Pitch OFF)* | `Zero-Latency` (**45 ms**) | `onset` (`pulse 1→0`), `onsetDensity`, `tempoBpm`, `centroid` |
| **🎷 Vents / Cuivres** | HPF 70 Hz · Gate -64 dB | Loud · Onset · Pitch · Spec · Meta | `FluidAmpSlice` (110 ms) · `YinFFT` (70–2200 Hz) | `loudnessDb`, `centroid`, `melodicContour`, `phraseDuration` |
| **🎹 Piano / Polyphonique** | HPF 35 Hz · Gate -68 dB | Loud · Onset · Spec · Meta *(Pitch OFF)* | `FluidAmpSlice` (65 ms) | `musicalEnergy`, `onset`, `centroid`, `silenceDuration` |
| **🎛️ Bus Électro / Mix** | HPF 28 Hz · Gate -78 dB | Loud · Onset · Spec · Meta *(Pitch OFF)* | `FluidOnsetSlice` (75 ms) | `musicalEnergy`, `rhythmicRegularity`, `timbreFlux`, `novelty` |

---

## Recette 1 — Voix : séparer Voyelles & Consonnes en OSC

### Option A — Rapide, zéro entraînement (`tonality` + `onset`)
- Applique le profil **🎤 Voix**.
- Route **`tonality`** en continu (`rt`) :
  - **Voyelles** (voisées, harmoniques) → `tonality` proche de **`1.0`**.
  - **Consonnes sourdes** (`s, ch, f, p, t, k`) → `tonality` proche de **`0.0`** (et `flatness` haute).
- Route **`onset`** en mode `pulse` (`1 → 0`, 50 ms) pour déclencher sur les attaques consonantiques / plosives.
- *Limite :* les consonnes voisées (`m, n, v, z, l`) gardent une `tonality` moyenne → utilise l'Option B si tu veux les isoler nettement.

### Option B — Précise : **Carte 7 (ML Timbre sur 13 MFCC + 4 Spectraux)**
1. Applique le profil **🎤 Voix** → les 3 classes ML sont déjà prêtes (`Voyelles`, `Fricatives (s,ch,f)`, `Plosives (p,t,k)`) avec un lissage rapide (`smoothFrames = 2`).
2. Active la **Carte 7 (ML)**, clique `● Rec` 3–5 secondes sur chaque famille avec la voix réelle, puis **`⚡ Entraîner`**.
3. Route en OSC :
   - **`mlProb0`** → intensité *Voyelles* (`0.0 – 1.0`, ex. opacité d'une texture fluide)
   - **`mlProb1`** → intensité *Fricatives* (`0.0 – 1.0`, ex. grain / particules / filtre aigu)
   - **`mlProb2`** → intensité *Plosives* (ou `mlClass` pour un sélecteur discret)
4. **Pièges à éviter :** ne descends **jamais** le `LPF` sous 10 kHz (les sifflantes `s / ch / f` vivent entre 4 et 10 kHz), et règle `minLoudDb` juste au-dessus du bruit de fond de scène.

---

## Recette 2 — Cordes frottées & Solistes : phrasé, énergie et modes de jeu

- **Suivi expressif pour lumière / vidéo** : applique **🎻 Cordes frottées**, puis route **`musicalEnergy`** (combinaison fluide volume + brillance + densité) et **`phraseActive`** (`1` quand le musicien joue, `0` pendant les respirations).
- **Changements d'archet legato** : le profil active `FluidOnsetSlice` (flux spectral), qui détecte une nouvelle note ou un changement de corde même sans chute d'amplitude.
- **Modes de jeu en direct** : active la **Carte 7 (ML)** (pré-remplie `Arco / Pizz / Sul Pont / Bruit`), enregistre 4 secondes de chaque technique, puis règle **`minConf` (55–65 %)** pour éviter les bascules nerveuses entre deux classes.
- **Note tenue propre** : active **Sample & Hold** dans l'Étape 4 (`pitchMidi`) pour que la hauteur reste figée sur la dernière note juste pendant les silences.

---

## Recette 3 — Percussions & Batterie : attaques nettes sans doubles déclenchements

- Applique **🥁 Percussions / Batterie** (`Pitch` est coupé pour économiser le CPU et `antibisMs` est à `45 ms`).
- **Choisir le bon mode Onset selon la source :**
  - `Zero-Latency` *(défaut du profil)* : réactivité maximale sur peaux, caisse claire, woodblock.
  - `FluidAmpSlice` : idéal sur grosse caisse ou tom résonant (s'adapte au niveau de résonance).
  - `FluidOnsetSlice` : idéal sur cymbales ou kit repris en overhead (détecte les changements de timbre).
- **Anti-rebond :** augmente **`antibisMs`** (`60–120 ms`) si un seul coup déclenche deux fois ; baisse-le (`25–40 ms`) pour suivre des roulements rapides.
- **Fût vs Cymbale sans ML :** route **`centroid`** en mode **`Snapshot` (sur attaque)** → chaque frappe envoie une seule valeur propre (`bas` = peau/grosse caisse, `haut` = cymbale/rimshot).
- **Vers Resolume / D::Light / Max :** choisis le comportement d'attaque **`Pulse 1 → 0`** (50 ms) pour déclencher proprement un bouton ou un flash.

---

## Recette 4 — Vents, Cuivres & Piano / Polyphonique

- **🎷 Vents / Cuivres** : combine **`loudnessDb`** (courbe `log` pour adoucir les *ff*) + **`centroid`** (la brillance suit directement la pression d'air et le timbre) + **`melodicContour`** (`< 0.5` phrase descendante, `> 0.5` phrase montante).
- **🎹 Piano / Harpe / Guitare** : le profil coupe **`Pitch`** par défaut (un accord perturbe les détecteurs monophoniques) et utilise **`FluidAmpSlice`** pour capter chaque nouvelle attaque même avec la pédale de sustain enfoncée. Réactive `Pitch` uniquement sur les passages strictement monodiques.

---

## Recette 5 — Bus Électro & Ensemble Multi-Instruments (Dante)

- **Bus électronique / mix global** : applique **🎛️ Bus Électro / Mix** → **`musicalEnergy`**, **`rhythmicRegularity`** (monte quand un groove régulier s'installe) et **`timbreFlux`** (réagit aux ouvertures de filtre et changements de scène sonore).
- **Ensemble de 4 à 16 musiciens sur Dante** :
  1. Active uniquement les tranches nécessaires et patche chaque entrée directement depuis le rack (`In ▾`).
  2. Utilise les **méta-descripteurs d'ensemble** sur n'importe quelle tranche active : **`ensembleVoices`** (nombre de musiciens qui jouent en même temps), **`ensembleEnergy`** (énergie globale du plateau) et **`ensembleDensity`** (activité rythmique cumulée).
  3. Découpe ton spectacle en **Cues** : une Cue peut activer la tranche *Voix* au Tableau 1, basculer sur *Percussions + Cordes* au Tableau 2 avec un fade de `2.0 s`, et garder les tranches inutilisées en bypass DSP.
  4. En répétition, utilise **`🔇 Mute OSC`** (bandeau supérieur) pour régler tes tranches sans envoyer un seul paquet vers la régie lumière ou vidéo.
