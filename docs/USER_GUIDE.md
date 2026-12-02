# Guide Utilisateur — `analysis-and-descriptors`

> **Public visé :** Régisseurs son/vidéo/lumière, artistes et opérateurs live — **aucune connaissance en SuperCollider ou en traitement du signal n'est requise**.

---

## 1. Philosophie : une « Tranche de Console d'Analyse »

`analysis-and-descriptors` est un outil d'**analyse audio pure** (il ne renvoie **jamais** d'audio vers les sorties matérielles : **zéro risque de larsen**). Il peut écouter jusqu'à **64 entrées physiques** (carte son USB/Thunderbolt ou **Dante Virtual Soundcard**) réparties sur des **tranches d'analyse** indépendantes, et envoyer les paramètres extraits en **OSC** vers vos logiciels vidéo, lumière ou audio (**Resolume**, **TouchDesigner**, **Max/MSP**, **Millumin**, **QLab**, consoles lumière…).

Chaque tranche suit le chemin intuitif d'une console audio, de haut en bas :

```text
1. ENTRÉE (Bus physique 1..64 — carte son ou Dante)
       │
2. PRÉTRAITEMENT (Gain d'analyse, Coupe-bas HPF, Noise Gate)
       │
3. ANALYSES AUDIO ACTIVABLES (chacune documentée, affichée dans le graphe uniquement si ON)
       │
4. CONDITIONNEMENT (Auto-calibration « Learn » p05/p95 → 0.0..1.0)
       │
5. ENVOIS OSC (Adresses dynamiques par appli cible + contrôle anti-saturation UDP)
```

---

## 2. Démarrer & Quitter Proprement

- **App macOS (recommandée pour les usagers)** : exécutez une fois `./scripts/build_macos_app.sh` pour générer `dist/Analysis & Descriptors.app`, puis double-cliquez sur l'application (aucune fenêtre Terminal, logs dans `~/Library/Logs/analysis-and-descriptors.log`).
- **Lanceur script** : double-cliquez sur **`launch.command`** à la racine du projet (ou `./launch.command` dans le Terminal). Le moteur démarre sur une **Cuelist vide** prête à l'emploi.
- **Mode sans écran** : `./launch.command --headless` lance uniquement le moteur SuperCollider.
- **Quitter proprement** : cliquez sur **`⏻ Quitter`** en haut à droite → arrête proprement `scsynth`, `sclang` et le serveur web.
- **Langue & Schéma** : basculez **`FR | EN`** et masquez/affichez le **`Schéma`** ou les **`Graphes`** depuis la barre supérieure.

---

## 3. Configuration Machine (une seule fois, hors Cues)

Cliquez sur **`⚙ Audio & Réseau`** en haut. Ces réglages sont enregistrés dans **`config/machine.json`** et **ne sont jamais sauvegardés dans les Cuelists (`cues/*.json`)**.

### A. Entrée Audio (Dante 16 / 32 / 64 ch & multi-applis)
1. **Carte son / Interface d'entrée** : sélectionnez votre carte (ex. *KT-USB*, *Fireface UCX*, *Dante Virtual Soundcard*, *BlackHole 64ch*).
2. **Nombre d'entrées physiques** : `16`, `32` ou **`64` entrées** (pour accéder à tous les canaux Dante). Chaque tranche d'analyse choisit ensuite librement son numéro d'entrée physique (`In 1..64`).
3. **Fréquence d'échantillonnage** : laissez **`Auto — suivre la carte son (recommandé)`**. Le moteur adopte la fréquence déjà active dans macOS (48 kHz ou **96 kHz** sur `KT-USB` / `Fireface`) sans jamais créer de conflit d'horloge avec Max/MSP ou Ableton Live.
4. **Aucune sortie audio** : la sortie est gérée silencieusement en interne uniquement pour l'horloge CoreAudio ; aucun signal n'est renvoyé vers les enceintes.

### B. Réseaux : Séparation Audio-over-IP (Dante) vs Data (OSC)
En live, on sépare toujours le réseau audio Dante du réseau de données OSC :
1. Le tableau affiche toutes les interfaces réseau de votre Mac (`lo0`, Wi-Fi `en0`, adaptateurs Ethernet `enX`…) avec leur IP et leur broadcast de sous-réseau.
2. Indiquez votre **Interface réservée Audio-over-IP (Dante / AES67)** (garde-fou : l'UI vous alerte si une cible OSC pointe par erreur sur ce sous-réseau).
3. Choisissez votre **Interface Réseau Data (Envoi OSC)**.
4. Utilisez **127.0.0.1** (même Mac), **IP Data** ou **Broadcast Data (`.255`)** — le broadcast reste ciblé sur le sous-réseau Data (jamais de `255.255.255.255` qui arroserait Dante) — et renseignez les IP/ports de vos différentes machines réceptrices.

---

## 4. Glossaire des Prétraitements & Analyses

### Étape 2 — Prétraitement (avant l'analyse)
- **Gain d'analyse (dB)** : ajuste le niveau vu par les analyseurs sans modifier aucun volume audio.
- **Coupe-bas HPF (Hz)** : supprime les grondements de scène, bruits de pas et basses fréquences parasites avant de calculer la hauteur ou le spectre.
- **Noise Gate (dB)** : coupe le bruit de fond pendant les silences pour éviter des valeurs erratiques.

### Étape 3 — Analyses Audio (chacune activable & mémorisée Cue par Cue)
- **Volume / Loudness (`FluidLoudness`)** : puissance sonore perçue en dB. Idéal pour piloter une opacité vidéo, un dimmer lumière ou une taille.
- **Enveloppe & Détection d'Attaques** (3 algorithmes au choix + verrouillage **Antibis** en ms et **Probabilité** 0–100 %) :
  - **Enveloppe & Transitoires (Zéro-latence)** : suiveur d'enveloppe asymétrique ultra-rapide sans latence + seuil. Idéal pour percussions et attaques franches.
  - **`FluidAmpSlice` (Différentiel)** : détecte une nouvelle attaque même par-dessus un son déjà tenu.
  - **`FluidOnsetSlice` (Spectral)** : détecte les changements de note ou de timbre sans pic de volume (jeu legato).
- **Hauteur / Pitch (`FluidPitch`)** : note jouée (MIDI & Hz), stabilisée par un filtre médian anti-saut d'octave et un *Sample & Hold* qui conserve la dernière note valide pendant le silence.
- **Spectre & Timbre (`FluidSpectralShape` + `Novelty`)** :
  - *Centroid* (brillance : sourd ↔ aigu), *Spread* (largeur spectrale), *Flatness* (tonal ↔ bruité), *3 Rolloffs* (5 %, 50 %, 95 %), *Crest* et *Novelty* (rupture brutale de timbre).
- **MFCC (13) & Bandes Mel (16)** : empreinte timbrale multi-bandes (13 coefficients cepstraux + 16 bandes perceptives). **OFF par défaut** pour économiser le CPU ; à activer pour de la reconnaissance de timbre ou des visuels multi-bandes.
- **Méta-descripteurs temporels** : densité d'attaques (`evts/s`), vitesse normalisée (`speed` qui redescend doucement à 0 au silence), tempo estimé (`BPM`), et tendances (*crescendo / decrescendo*).

> **Graphe indicatif** : actif par défaut en format compact, il n'affiche **que** les courbes des analyses cochées sur la tranche. Cliquez **`Graphes : ON → OFF`** en haut pour le masquer entièrement.

---

## 5. Conditionnement (*Learn*), OSC Dynamique & Anti-Saturation UDP

- **Learn (`p05` / `p95`)** : cliquez **`● Learn`**, faites jouer l'instrument du plus doux au plus fort pendant 5 secondes, puis cliquez **`■ Stop Learn`**. Les descripteurs sont automatiquement calibrés entre `0.0` et `1.0`.
- **Tiroir `Courbe & Lissage ▾`** : ajuste finement par descripteur la courbe (`lin`, `log`, `exp`, `inv`), l'inversion (`1 - x`), le lissage asymétrique attaque/relâchement (ms), le filtre médian (`1/3/5/7`) et le seuil S&H de confiance Pitch.
- **Messages OSC dynamiques** : cliquez **`+ Machine / Appli`** (presets *Resolume*, *TouchDesigner*, *Max/MSP*, *Millumin*, *Lumière/DMX*, *QLab*, *Perso*) puis **`+ Route OSC`** (ou **`✎`**). L'adresse OSC s'adapte au logiciel cible et reste librement modifiable.
- **Protection contre la saturation UDP & Moniteur** :
  1. **Plafond de débit (`maxRateHz`)** configurable par machine cible (ex. 30 Hz lumière, 60 Hz vidéo, 100 Hz audio).
  2. **Deadband (`send on change`)** : aucun paquet envoyé si la valeur ne change pas.
  3. **Priorité temps réel** : les impulsions d'attaque (`onset`), `snapshot` et *one-shots* passent immédiatement hors décimation.
  4. **Compteur live `UDP X msg/s`** en haut et par destination + tiroir repliable **`Moniteur OSC ▾`** (avec Pause / Effacer) pour inspecter le trafic sortant en direct.

---

## 6. Cuelist (Colonne de Gauche)

Toutes les actions Cuelist sont regroupées à gauche :
- **`📂 Charger…`** : ouvre n'importe quel fichier `.json` du dossier `cues/` (dont la démo `example_show.json`).
- **`💾 Sauver`** / **`Enreg. sous…`** / **`🗑 Vider`**.
- **`+ Nouvelle Cue`** / **`Mémoriser État`** : enregistre pour chaque tranche active ses analyses cochées, tous ses paramètres (prétraitement + analyseurs) et l'état de tous les **OSC Gates**.
- **Organisation & Éditeur visuel** : **`↑`** / **`↓`** pour réordonner, **`⧉`** pour dupliquer une Cue, et **`✎`** pour ouvrir l'**Éditeur de Cue** (`name`, `fadeTime`, `autoFollowSec`, `autoFollowTarget`, **One-Shots OSC** et **Triggers audio conditionnels**).
- **Conduite** : `◀` / `▶ GO` / `Suiv. ▶` / `■ Stop` (avec **barre de progression de fade** temps réel), raccourcis `Espace` / `→` / `←`, et pilotage OSC externe sur port `57120` (`/cue/go`, `/cue/next`, `/cue/prev`, `/cue/stop`, `/gate`).
