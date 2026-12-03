# Guide Utilisateur — `analysis-and-descriptors`

> **Public visé :** Régisseurs son/vidéo/lumière, artistes et opérateurs live — **aucune connaissance en SuperCollider ou en traitement du signal n'est requise**.

---

## 1. Philosophie : une « Tranche de Console d'Analyse »

`analysis-and-descriptors` est un outil d'**analyse audio pure** (il ne renvoie **jamais** d'audio vers les sorties matérielles : **zéro risque de larsen**). Il met à disposition **16 tranches d'analyse simultanées** (voies de traitement DSP), dont chacune peut **patcher librement n'importe quelle entrée physique de 1 à 128** de votre carte son USB/Thunderbolt, ADAT, MADI ou **Dante Virtual Soundcard** (ex. `18` entrées sur RME Fireface UCX, `64` entrées sur DVS → `Tranche 1 ← In 38`), et envoie les paramètres extraits en **OSC** vers vos logiciels vidéo, lumière ou audio (**Resolume**, **TouchDesigner**, **Max/MSP**, **Millumin**, **QLab**, consoles lumière…).

Chaque tranche suit le chemin intuitif d'une console audio, de haut en bas :

```text
1. ENTRÉE (16 tranches de traitement ← patch libre sur les entrées physiques 1..128)
       │   (ou lecteur de simulation silencieux indépendant par tranche)
2. PRÉTRAITEMENT (Gain d'analyse, Coupe-bas HPF, Noise Gate)
       │
3. ANALYSES AUDIO ACTIVABLES (1..7, chacune documentée, affichée dans le graphe uniquement si ON)
       │
4. CONDITIONNEMENT (Auto-calibration « Learn » p05/p95 → 0.0..1.0)
       │
5. ENVOIS OSC (Adresses dynamiques par appli cible + contrôle anti-saturation UDP)
```

---

## 2. Installation (SuperCollider + FluCoMa) & Démarrage

`analysis-and-descriptors` fonctionne à partir d'un simple lanceur léger (aucun installateur lourd, aucun paquet `npm` ou `pip` à installer). En coulisses, le lanceur exécute **SuperCollider** en arrière-plan (vous n'avez jamais besoin d'ouvrir l'éditeur SuperCollider ni d'écrire de code) et s'appuie sur l'extension DSP **FluCoMa** pour tous les descripteurs temps réel.

### A. Installer SuperCollider & FluCoMa (une seule fois par ordinateur)

1. **SuperCollider** (`sclang` + `scsynth`) — télécharger sur **[supercollider.github.io/downloads](https://supercollider.github.io/downloads)** :
   - **macOS** : ouvrir le `.dmg` et glisser `SuperCollider.app` dans `/Applications/`.
   - **Windows** : exécuter l'installeur `.exe` (`C:\Program Files\SuperCollider-*`).
   - **Linux** : installer via le gestionnaire de paquets (ex. `sudo apt install supercollider`) avec **PipeWire-JACK** ou **JACK**.
2. **FluCoMa pour SuperCollider** *(indispensable — fournit `FluidLoudness`, `FluidPitch`, `FluidAmpSlice`, `FluidOnsetSlice`, `FluidSpectralShape`, `FluidNoveltyFeature`, `FluidMFCC`, `FluidMelBands`)* :
   - Télécharger **FluCoMa for SuperCollider** pour votre système sur **[flucoma.org/download](https://www.flucoma.org/download/)** (ou [GitHub Releases](https://github.com/flucoma/flucoma-sc/releases)).
   - Décompresser l'archive et copier le dossier **`FluidCorpusManipulation`** dans le dossier **`Extensions/`** de SuperCollider *(créez `Extensions` s'il n'existe pas encore)* :
     - **macOS** : `~/Library/Application Support/SuperCollider/Extensions/`
     - **Windows** : `%LOCALAPPDATA%\SuperCollider\Extensions\` *(ex. `C:\Users\<Nom>\AppData\Local\SuperCollider\Extensions\`)*
     - **Linux** : `~/.local/share/SuperCollider/Extensions/`
   - *Astuce* : vous pouvez aussi ouvrir SuperCollider une fois puis cliquer sur **File → Open user support directory** pour accéder directement au bon dossier.
   - *Note macOS Gatekeeper* : si macOS bloque les fichiers `.scx` de FluCoMa au premier lancement, exécutez une fois dans le Terminal :  
     `xattr -dr com.apple.quarantine ~/Library/Application\ Support/SuperCollider/Extensions/FluidCorpusManipulation`
3. **Python 3** *(bibliothèque standard uniquement, zéro `pip install`)* : déjà présent sur macOS/Linux ; sur Windows, installer depuis [python.org/downloads](https://www.python.org/downloads/) en cochant **« Add Python to PATH »**.
4. *(Optionnel)* **SC3-plugins** dans le même dossier `Extensions/` uniquement si vous souhaitez l'algorithme de hauteur `Tartini` (`SC Pitch` et `FluidPitch` fonctionnent sans).

### B. Démarrer & Quitter Proprement

- **Lanceur par système d'exploitation** (chacun vérifie automatiquement la présence de SuperCollider et FluCoMa, démarre sur une **Cuelist vide** prête à l'emploi et ouvre l'interface web) :
  - **macOS** : double-cliquez sur **`launch.command`** dans le Finder (ou `./launch.command` dans le Terminal).
  - **Windows** : double-cliquez sur **`launch.bat`** dans l'Explorateur (ou `launch.bat` en ligne de commande).
  - **Linux** : lancez **`./launch.sh`** (`chmod +x launch.sh` la première fois si nécessaire).
- **Options CLI** (identiques sur les 3 systèmes) : `--no-browser` (moteur + bridge sans ouvrir le navigateur) ou `--headless` (moteur SuperCollider uniquement, piloté par OSC/MIDI).
- **Quitter proprement** : cliquez sur **`⏻ Quitter`** en haut à droite (ou `Ctrl+C` dans la fenêtre du lanceur) → arrête proprement `scsynth`, `sclang` et le bridge WebSocket.
- **Langue & Affichage** : basculez **`FR | EN`**, masquez/affichez **`Graphes`** ou **`Schéma`**, et repliez librement les étapes `1` à `5` (`▾ / ▸`).

---

## 3. Configuration Machine (une seule fois, hors Cues)

Cliquez sur **`⚙ Audio & Réseau`** en haut. Ces réglages sont enregistrés dans **`config/machine.json`** et **ne sont jamais sauvegardés dans les Cuelists (`cues/*.json`)**.

### A. Entrée Audio (16 tranches d'analyse ← jusqu'à 128 entrées physiques)
1. **Carte son / Interface d'entrée** : sélectionnez votre carte (ex. *KT-USB*, *Fireface UCX*, *Dante Virtual Soundcard*, *BlackHole 64ch*).
2. **Nombre d'entrées physiques accessibles** : `16`, **`18` (RME Fireface UCX)**, `24`, `32`, `48`, **`64` (Dante Virtual Soundcard 64)** ou **`128` (MADI / Dante 128)**.
   - **Distinction importante** : le moteur traite jusqu'à **16 tranches d'analyse en parallèle** (Tranches 1 à 16), mais **chaque tranche peut patcher librement n'importe quelle entrée physique** de votre carte son (ex. `Tranche 1 ← In 38`, `Tranche 2 ← In 51`), et ce patch peut même changer d'une Cue à l'autre !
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

### Étape 3 — Analyses Audio (1 à 6, cochables & mémorisées par Cue)
- **1. Volume / Loudness (`FluidLoudness`)** : puissance sonore perçue en dB. Idéal pour piloter une opacité vidéo, un dimmer lumière ou une taille. Réglez son lissage Attaque/Relâchement et la cadence DSP dans `⚙`.
- **2. Enveloppe & Attaques (Onsets)** — fournit **à la fois** un suivi d'enveloppe continu (`0..1`) et un déclencheur d'attaque immédiat, avec **3 algorithmes au choix** + verrouillage **Antibis** (ms) et **Probabilité** (0–100 %) :
  - **Enveloppe & Transitoires (Zéro-latence)** : suiveur rapide (réglez **Attaque env.**, **Decay env.**, Sensibilité, Seuil et Hystérésis). Idéal pour percussions, frappes et attaques nettes.
  - **`FluidAmpSlice` (Différentiel)** : compare une enveloppe rapide et une lente — détecte une nouvelle attaque **même par-dessus un son déjà tenu**.
  - **`FluidOnsetSlice` (Spectral)** : détecte les changements de note ou de timbre **sans pic de volume** (jeu *legato*, cordes, voix).
- **3. Hauteur / Pitch (`FluidPitch`)** : note jouée (MIDI & Hz), stabilisée par un filtre médian anti-saut d'octave et un *Sample & Hold* qui conserve la dernière note valide pendant le silence. Dans `⚙` : choix de l'algorithme (*YinFFT* recommandé, *Harmonic Product*, *Cepstrum*) et bande de fréquences Min/Max.
- **4. Spectre & Timbre (`FluidSpectralShape` + `Novelty`)** — décrit la « couleur » du son :
  - ***Centroid*** (brillance) : grave/sombre ↔ aigu/brillant (en MIDI).
  - ***Spread*** (largeur) : note pure/sinusoïdale ↔ accord riche ou bruit large.
  - ***Flatness*** (tonal vs bruité) : très négatif en dB = son tonal ; proche de `0 dB` = bruit blanc / souffle / cymbale.
  - ***Rolloff 5 % / 50 % / 95 %*** : fréquences MIDI sous lesquelles se concentrent 5 %, 50 % et 95 % de l'énergie.
  - ***Crest*** : saillance du pic fréquentiel dominant par rapport au spectre moyen.
  - ***Novelty*** : détecte une rupture brusque de couleur/timbre selon l'algorithme choisi dans `⚙` (*Spectrum*, *MFCC*, *Chroma/Harmonie*, *Pitch* ou *Loudness*).
- **5. MFCC (13) & Bandes Mel (16)** — **comprendre simplement** :
  - **16 Bandes Mel** : imaginez un **égaliseur graphique 16 bandes** du grave à l'aigu calibré sur la perception de l'oreille humaine. Envoyé en OSC comme liste de 16 valeurs, c'est parfait pour animer 16 barres, 16 projecteurs ou 16 zones vidéo !
  - **13 MFCC** : c'est la **signature de timbre / voyelle** du son (ex. distinguer un « A » d'un « I », ou un son mat d'un son métallique), *indépendamment du volume et de la note*. L'option **`c1..c13`** (défaut) ignore l'énergie globale pour isoler le timbre pur ; **`c0..c12`** inclut le volume dans `c0`. **OFF par défaut** (économie CPU) ; une fois coché, un graphe en barres dédié s'affiche automatiquement.
- **6. Méta-descripteurs musicaux & d'Ensemble (0 dépendance externe)** : traduisent le jeu en **6 familles musicales de haut niveau** (affichées en direct sur la carte 6 et routables en OSC / Triggers Audio) :
  1. **Énergie musicale globale (`musicalEnergy`, *Arousal*)** : 1 curseur unique `0.0 – 1.0` combinant Volume (40 %) + Vitesse d'attaques (25 %) + Brillance (20 %) + Flux timbral (15 %) — de *calme/sombre* à *intense/climax*.
  2. **Phrasé & Silence (`phraseActive`, `phraseDuration`, `silenceDuration`, `dutyCycle`)** : sait si l'instrument joue (`1`) ou respire (`0`, réglé via *Seuil Phrasé* dB et *Maintien Phrasé* s), depuis combien de secondes, et son ratio jeu/silence (*staccato ↔ legato*). Idéal pour déclencher un Cue après 3 s de silence !
  3. **Rythme & Groove (`rhythmicRegularity`, `speed`, `onsetDensity`, `tempoBpm`)** : régularité rythmique (`1.0` = pulsation métronomique · `0.0` = jeu libre/rubato), vitesse lissée et tempo estimé.
  4. **Geste mélodique (`melodicContour`, `pitchRange`, `pitchStability`)** : phrase montante (`> 0.5` ↗) ou descendante (`< 0.5` ↘), ambitus récent (demi-tons), note droite (`1.0`) vs vibrato/glissando.
  5. **Couleur & Texture (`tonality`, `timbreFlux`)** : note pure/chantée (`1.0`) vs souffle/bruit (`0.0`), et vitesse de transformation du timbre.
  6. **Ensemble multi-tranches (`ensembleVoices`, `ensembleEnergy`, `ensembleDensity`)** : combien de tranches actives jouent simultanément (*Solo ↔ Tutti*) et énergie collective de l'ensemble.
- **7. Classification Timbre / Modes de jeu (ML — optionnel, OFF par défaut)** : petit classifieur temps réel (*Small-Data ML* k-NN pondéré sur 13 MFCC + 4 descripteurs spectraux, **0 dépendance externe**) permettant de reconnaître **2 à 6 modes de jeu ou textures** (ex. *Arco / Pizz / Sul ponticello / Bruit*) en 30 s en balance :
  1. Cochez la carte 7 (active automatiquement MFCC & Spectre), nommez vos classes et cliquez **`● Rec`** 3–5 s sur chaque son (les silences sont ignorés).
  2. Cliquez **`⚡ Entraîner`** (< 10 ms) : la classe active, sa confiance et les **probabilités continues par classe** s'affichent en direct, se routent dans **`+ Route OSC → 8. Classification Timbre (ML)`** (`mlClass`, `mlConf`, `mlProbs`, `mlProb0..5`) ou en **Triggers Audio de Cue**, et sont **sauvegardés directement dans la Cuelist (`.json`)**.

### Comprendre les 3 modes d'envoi OSC (dans `+ Route OSC`)
1. **Continu (`rt`)** : envoie la mesure en permanence (rate-limité + deadband) — idéal pour les faders, positions, opacités.
2. **Snapshot** : *« prend une photo »* de la hauteur ou du timbre au moment exact de chaque attaque (après `Délai Snapshot`, défaut 15 ms) et **garde cette valeur fixe** jusqu'à l'attaque suivante — idéal pour changer une couleur ou une note uniquement à chaque nouvelle frappe !
3. **Impulsion d'attaque (`onset`)** — 3 comportements au choix selon le logiciel récepteur :
   - **Bang unique (`1`)** : un seul paquet `1` par frappe *(idéal Max/MSP, QLab, Millumin, séquenceurs)*.
   - **Trigger / Gate synthé (`1 → 0`)** : envoie `1` puis revient automatiquement à `0` après `pulseMs` ms *(idéal Resolume flash, TouchDesigner CHOP, DMX-OSC)*.
   - **Toggle (`0 ↔ 1`)** : bascule ON/OFF à chaque attaque.

> **Rappel `OSC Gate ouvert` & Simulation multi-tranches hors scène (16 lecteurs indépendants)** : les messages OSC ne partent que lorsque la tranche et l'analyse choisie sont actives (`ON`) ; si l'analyse est décochée, un badge `⏸ Analyse OFF` signale la mise en pause. Pour préparer un spectacle sans carte son ni micro, **chacune des 16 tranches possède son propre lecteur de simulation silencieux indépendant** : déposez vos `.wav`/`.aiff` dans **`audio_samples/`**, cliquez `↻` à l'étape 1 et lancez des fichiers différents en parallèle (ex. `cello_pizz.wav` sur la Tranche 1 + `hihat_figure.wav` sur la Tranche 2 en même temps). Chaque onglet de tranche affiche un badge ambre (`🎵 fichier`) et mémorise sa propre source lorsque vous passez d'une tranche à l'autre.

---

## 5. Conditionnement (*Learn*), OSC Dynamique & Moniteur Sans Autoscroll

- **Learn (`p05` / `p95` — calibrage statistique, pas de Machine Learning)** : cliquez **`● Learn`**, faites jouer l'instrument du plus doux au plus fort pendant 3–5 secondes, puis cliquez **`■ Stop Learn`**. Les bornes Min/Max sont automatiquement calibrées entre `0.0` et `1.0`, **sauvegardées dans la Cuelist (`.json`)**, **éditables à la main** (`Borne Min / Max`) dans **`Courbe & Lissage ▾`**, et **mémorisées + interpolées par Cue** !
- **Tiroir `Courbe & Lissage ▾`** : ajuste finement par descripteur les bornes `inMin / inMax`, la courbe (`lin`, `log`, `exp`, `inv`), l'inversion (`1 - x`), le lissage asymétrique attaque/relâchement (ms), le filtre médian (`1/3/5/7`) et le seuil S&H de confiance Pitch.
- **Messages OSC dynamiques** : cliquez **`+ Machine / Appli`** (presets *Resolume*, *TouchDesigner*, *Max/MSP*, *Millumin*, *Lumière/DMX*, *QLab*, *Perso*) puis **`+ Route OSC`** (ou **`✎`**). Le menu des paramètres suit exactement l'ordre `1..6` des analyses et génère automatiquement une adresse sémantique (ex. `/ch1/mfcc`, `/max/ch1/pitch/midi`).
- **Protection contre la saturation UDP & Moniteur OSC** :
  1. **Plafond de débit (`maxRateHz`)** configurable par machine cible (ex. 30 Hz lumière, 60 Hz vidéo, 100 Hz audio) + **Deadband (`send on change`)**.
  2. **Priorité temps réel** : les attaques (`onset`), `snapshot` et *one-shots* contournent la décimation.
  3. **Moniteur OSC (`Moniteur OSC ▾`)** sans autoscroll : choisissez **Page (12 lignes · auto-clear)** ou **Valeurs Live (1 ligne / adresse)**, avec bouton **`⚡ Ping Test`** et Pause/Effacer.

---

## 6. Séquentiel Cuelist (façon D::Light) & Modes `Edit` / `Show`

Le panneau de gauche affiche la **fenêtre de 4 Cues à autoscroll automatique** ; le **graphe indicatif en direct** (masquable via `Graphes : ON/OFF`) se place **entre les étapes 2 et 3 en mode Edit**, et **juste au-dessus de la Cuelist en mode Show** :
- **Code couleur franc** : **ACTIVE = Bleu** (bandeau supérieur sous le graphe) + **Bleu clair** (ligne active dans la liste) · **NEXT = Jaune** (prochaine Cue prête à partir — un clic sur n'importe quelle Cue la place en Next jaune).
- **Conduite séquentielle façon D::Light** :
  - **`▶ GO`** (`Espace`) : enchaîne vers la Cue **Next (jaune)** avec son `fadeTime` (ou le champ `Fade`).
  - **`◀ GO-BACK`** (`Shift+Espace`) : revient à la Cue précédente en **fade inversé** (utilise le `fadeTime` de la Cue active).
  - **`⏮ Step -`** (`←`) / **`Step + ⏭`** (`→`) : saut immédiat **sans fade (`0 s`)**.
  - **`■ Stop`** (`Échap`) : stoppe les fades, auto-follows et triggers audio en cours.
- **Modes `✎ Edit` | `🎬 Show`** (en haut) : le mode **Show** masque toute l'édition, agrandit le séquentiel + graphe + mini-bargraphes des tranches actives, et verrouille les boutons destructifs (`🗑`, `✕`, `✎`, `↑`/`↓`).
- **Gestion & Édition** : **`📂 Charger…`**, **`💾 Sauver`**, **`Enreg. sous…`**, **`🗑 Vider`**, **`+ Nouvelle Cue`**, **`Mémoriser État`**, **`↑`/`↓`**, **`⧉`** (dupliquer), **`✎`** (Éditeur visuel : `fadeTime`, Auto-Follow, One-Shots, Triggers audio) et pilotage OSC externe sur port `57120` (`/cue/go`, `/cue/next`, `/cue/prev`, `/cue/stop`, `/gate`).
