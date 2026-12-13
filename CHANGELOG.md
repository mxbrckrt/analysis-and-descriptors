# Changelog — `analysis-and-descriptors`

Toutes les évolutions notables de ce projet sont documentées ici.

## [0.5.8] - 2026-12-13
### 6 Profils d'Instruments (Presets de Tranche) & Guide de Recettes Musicales (FR / EN)
- **6 Profils d'instruments en 1 clic** ([`sc/engine/ui_server.scd`](sc/engine/ui_server.scd), [`sc/engine/ml_classifier.scd`](sc/engine/ml_classifier.scd), [`ui/web/index.html`](ui/web/index.html), [`ui/web/app.js`](ui/web/app.js), [`ui/web/styles.css`](ui/web/styles.css), [`ui/web/i18n.js`](ui/web/i18n.js)) :
  - Nouveau sélecteur **`Profil d'instrument (Preset)`** à l'Étape 1 (`/ui/cmd/channel/preset [ch, presetId]`) : **🎤 Voix (Voyelles & Consonnes)**, **🎻 Cordes frottées**, **🥁 Percussions / Batterie**, **🎷 Vents / Cuivres**, **🎹 Piano / Polyphonique**, **🎛️ Bus Électro / Mix**.
  - Pré-règle les Étapes 2 & 3 (HPF/LPF, Gate, analyses ON/OFF, algo Onset & `antibis`, algo Pitch & plage Hz, méta-descripteurs et classes ML de départ via `seedStarterClasses` — sans jamais écraser un modèle ML déjà entraîné ni toucher aux routes OSC).
- **Documentation dédiée « Recettes & Usages Musicaux » (FR & EN)** :
  - Création de [`docs/MUSICAL_RECIPES.md`](docs/MUSICAL_RECIPES.md) et [`docs/MUSICAL_RECIPES_EN.md`](docs/MUSICAL_RECIPES_EN.md) (règle d'or en 30 s, tableau comparatif des 6 profils, 5 recettes concrètes dont **Voix : Voyelles vs Consonnes** via `tonality` ou Carte 7 ML).
  - Accessibles en 1 clic dans la modale **`📖 Concepts & Docs`** et référencées dans [`README.md`](README.md).
- Vérification : audits statiques (`STATIC_AUDIT_OK`, 667 clés FR/EN) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **68/68 PASS**.

## [0.5.7] - 2026-12-09
### Envoi vers la Corbeille système (`Move to Trash`) dans « Charger une Cuelist »
- **Commande multi-OS sans dépendance** ([`sc/engine/ui_server.scd`](sc/engine/ui_server.scd)) :
  - Ajout de `/ui/cmd/cuelist/trash [filename]` (strictement sandboxé aux `.json` de `cues/`) déplaçant le fichier vers la Corbeille système sans jamais la vider (`~/.Trash` sur macOS avec déduplication de nom, `~/.local/share/Trash/{files,info}` sur Linux, `SendToRecycleBin` via PowerShell sur Windows).
  - Si la Cuelist déplacée est celle actuellement chargée, le show en mémoire continue sans interruption (`currentFilePath = nil`, `dirtyFile = true`).
- **Bouton `🗑` sécurisé** ([`ui/web/app.js`](ui/web/app.js), [`ui/web/styles.css`](ui/web/styles.css), [`ui/web/i18n.js`](ui/web/i18n.js)) :
  - Affiché uniquement en mode `Edit` dans la fenêtre « Charger une Cuelist », avec badge `active` sur le fichier en cours et confirmation explicite avant déplacement.
- Vérification : audits statiques (`STATIC_AUDIT_OK`, 658 clés FR/EN) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **64/64 PASS**.

## [0.5.6] - 2026-12-09
### Comparateur de Cuelists & Import de Cues (Fenêtre intégrée + 2e fenêtre dédiée `/?view=compare`)
- **Backend d'inspection & d'import sécurisé** ([`sc/engine/cuelist.scd`](sc/engine/cuelist.scd), [`sc/engine/ui_server.scd`](sc/engine/ui_server.scd), [`ui/bridge/ws_osc_bridge.py`](ui/bridge/ws_osc_bridge.py)) :
  - Accès HTTP lecture seule `/cues/*.json` dans le micro-bridge (sans limite de taille UDP et sans perturber le show en cours).
  - Ajout de `buildCueSummary` (`/ui/cmd/cue/inspect` → `/ui/cue/detail`) et `importCueFromFile` (`/ui/cmd/cue/import_from_file`) côté `sclang` (source unique de vérité) : copie profonde d'une Cue source vers la Cuelist active (ajout à la fin, insertion après sélection, ou remplacement), gestion anti-collision d'`id`, et fusion optionnelle non destructive des routes & cibles OSC manquantes (portes fermées jusqu'au rappel, overrides réseau locaux préservés).
- **Interface Comparateur côte à côte & Fenêtre pop-out** ([`ui/web/index.html`](ui/web/index.html), [`ui/web/styles.css`](ui/web/styles.css), [`ui/web/app.js`](ui/web/app.js), [`ui/web/i18n.js`](ui/web/i18n.js)) :
  - Nouveau bouton **`⇄ Comparer…`** dans la barre de fichiers Cuelist (mode `Edit`) ouvrant le comparateur côte à côte (Source à gauche / Destination active à droite) avec bouton **`↗ Nouvelle fenêtre`** (`/?view=compare`, synchronisée en temps réel via WebSocket, idéale en double écran).
  - Tableau de comparaison **Cue à Cue** surlignant en ambre les différences (Nom/Fade, Tranches & Patch `In`, Analyses actives, DSP clés, Learn & Meta, OSC Gates ouverts, One-Shots/Triggers/MIDI).
- Vérification : audits statiques Python/JS/HTML/i18n FR-EN (`STATIC_AUDIT_OK`, 656 clés) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **63/63 PASS**.

## [0.5.5] - 2026-12-09
### Refonte Rack Tranches (Strips) : VU-mètres temps réel, Détection Signal Matériel & Patch Direct `In ▾`
- **Télémétrie matérielle ultra-légère** ([`sc/synthdefs/ad_synthdefs.scd`](sc/synthdefs/ad_synthdefs.scd), [`sc/engine/dsp_manager.scd`](sc/engine/dsp_manager.scd), [`sc/engine/ui_server.scd`](sc/engine/ui_server.scd)) :
  - Nouveau SynthDef `\ad_hw_meter_16` (~0,1 % CPU par bloc de 16 entrées physiques, jusqu'à 64 canaux) publiant `/ui/telem/hw_levels` à 10 Hz, permettant de voir immédiatement quelles entrées carte son / Dante reçoivent du signal même sur des tranches désactivées (`OFF`).
  - Remise à `-120 dB` propre dans `/ui/telem/overview` lorsqu'une tranche est bypassée (`OFF`) pour éviter tout mètre figé.
  - Nouvelle commande `/ui/cmd/channels/patch_1to16` pour rétablir un patch `1:1` (`T1..T16 ← In 1..16`) en 1 clic côté `sclang`.
- **Rack Console unifié** ([`ui/web/index.html`](ui/web/index.html), [`ui/web/styles.css`](ui/web/styles.css), [`ui/web/app.js`](ui/web/app.js), [`ui/web/i18n.js`](ui/web/i18n.js)) :
  - Suppression du doublon barre d'onglets + tiroir : une seule grille claire avec sélecteur **`Actives` | `Toutes (16)`** et badge `X / 16`.
  - **Pilule de détection signal live** (`● Signal : In 1 · In 5 …`) en en-tête : cliquer sur un `In X` focalise la tranche qui l'utilise ou le patche directement dans la tranche sélectionnée.
  - **Chaque carte de tranche** affiche : LED signal + nom + flash onset + **bouton `ON / OFF` dédié** (cliquer sur la carte sélectionne la tranche sans jamais couper le DSP par erreur) + **VU-mètre horizontal live & niveau dB** (niveau analysé si `ON`, prévisualisation temps réel du bus matériel si `OFF`) + **sélecteur d'entrée `In ▾` intégré** (ou badge ambre en mode simulation).
- Vérification : audits statiques JS/HTML/i18n FR-EN et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) (**59/59 PASS**).

## [0.5.4] - 2026-12-09
### Repli automatique CoreAudio intelligent (désaccord SR Entrée/Sortie, ex. Dante Virtual Soundcard)
- **Récupération automatique au boot et lors d'un redémarrage audio** ([`sc/engine/machine_config.scd`](sc/engine/machine_config.scd), [`sc/main.scd`](sc/main.scd)) :
  - Ajout de `fallbackAudioCandidates` : lorsque le périphérique par défaut du système échoue (cas classique macOS où l'Entrée est restée sur le micro interne à `44100 Hz` alors que la Sortie est sur `Dante Virtual Soundcard` verrouillé à `48000 Hz`), le moteur essaie désormais automatiquement les interfaces **full-duplex** (même horloge en entrée et en sortie, en priorisant Dante / interfaces dédiées avant les pilotes utilitaires), puis `48000 / 44100 Hz` sur le périphérique par défaut, au lieu de bloquer au démarrage.
- Vérification : `python3 -m json.tool config/machine.json` et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) exécutée avec désaccord CoreAudio réel (`Micro MacBook Pro` 44.1 kHz / `Dante Virtual Soundcard` 48 kHz) → récupération automatique + **57/57 PASS**.

## [0.5.3] - 2026-12-03
### Documentation d'installation SuperCollider + FluCoMa (macOS, Windows, Linux) & Robustesse Lanceurs Multi-OS
- **Documentation complète d'installation** (`README.md`, `docs/USER_GUIDE.md`, `docs/USER_GUIDE_EN.md`) :
  - Marche à suivre détaillée étape par étape pour installer **SuperCollider** et l'extension **FluCoMa** (`FluidCorpusManipulation` dans le dossier `Extensions/` exact sur **macOS**, **Windows** et **Linux**, astuce *Open user support directory*, note Gatekeeper macOS, Python 3 sans `pip`, et `SC3-plugins` optionnel).
  - Clarification du démarrage par lanceur natif léger (`launch.command` macOS, `launch.bat` Windows, `launch.sh` Linux) et mise à jour de l'arborescence du dépôt (`examples/`, lanceurs multi-OS, URL GitHub).
- **Lanceurs multi-OS renforcés** (`launch.command`, `launch.sh`, `launch.bat`) :
  - Détection automatique de `SuperCollider.app` sur macOS dans tous les emplacements usuels (`/Applications/SuperCollider.app`, `/Applications/SuperCollider/SuperCollider.app`, `/Applications/supercollider/SuperCollider.app`, `PATH` et surcharge `$SCLANG`).
  - Pré-vérification FluCoMa harmonisée (`FluidCorpusManipulation` / `FluCoMa` / `FluidPitch`) sur les 3 systèmes, plus fallback `py -3` sous Windows.
- Vérification : `bash -n launch.command launch.sh` et contrôle de détection `sclang` + FluCoMa sur macOS.

## [0.5.0] - 2026-12-03
### Sécurité Scène (`Mute OSC`, Alerte Simulation, `●` Non Sauvé, `MIDI Learn`), Passe-Bande `LPF`, `minConf` ML, Fiche OSC, Exemples & Multi-OS
- **Sécurité & confort de scène** (`sc/engine/osc_router.scd`, `cuelist.scd`, `ui_server.scd`, `ui/web/`) :
  - **Coupe-circuit maître `🔇 Mute OSC`** (`/ui/cmd/osc/mute`) dans le bandeau supérieur : bloque instantanément tous les paquets OSC sortants (RT, attaques, snapshots, one-shots) sans toucher aux Gates ni aux Cues.
  - **Bandeau d'alerte simulation active + `■ Couper tous les tests`** (`/ui/cmd/test/stop_all`) : avertissement ambre bien visible dès qu'une tranche lit un fichier test (notamment en mode `🎬 Show`), permettant de revenir aux entrées micro en 1 clic.
  - **Indicateurs non sauvegardé (`●`)** (`dirtyCue` / `dirtyFile`) sur le nom de projet, `Mémoriser État` et `Sauvegarder`.
  - **MIDI Learn & activité externe** : panneau dédié **`🎹 Contrôle Externe (MIDI & OSC)`** directement en bas de la Cuelist (`↻ MIDI`, **`🎹 Learn Cue`** en 1 clic, liste des contrôleurs MIDI, rappel port OSC `:57120`), badge `🎹 Note/CC/PC` sur les lignes de la Cuelist, section 3 dans `⚙ Audio & Réseau`, section 4 complète dans l'éditeur `✎` de Cue et pilule **`🎹 MIDI/OSC :57120`** toujours visible dans le bandeau supérieur (`/ui/cmd/midi/scan`, `/ui/cmd/midi/learn`, `/ui/telem/ext_ctrl`).
- **Précision DSP & ML** (`sc/synthdefs/ad_synthdefs.scd`, `dsp_manager.scd`, `cuelist.scd`, `ml_classifier.scd`, `ui/web/`) :
  - **Filtre coupe-haut `LPF` (`lpfFreq`, `lpfBypass` = OFF par défaut)** à l'Étape 2, formant un passe-bande (`HPF + LPF`) contre la repisse scénique, mémorisé et interpolé par Cue.
  - **Hystérésis de confiance `minConf` (défaut 55 %)** sur la Carte 7 ML : empêche les bascules de `mlClass` sur les trames ambiguës.
- **Interopérabilité, Exemples & Multi-OS** :
  - **Bloc MIDI & Contrôle Externe repliable (au-dessus de la Cuelist, `edit-only`), stocké dans `config/machine.json` + Filtre Périphérique + `Latch/Toggle` + Page `📡 OSC IN/OUT`** (`sc/engine/machine_config.scd`, `cuelist.scd`, `ui_server.scd`, `main.scd`, `ui/web/`) :
    - Panneau repliable (`▸ / ▾`, replié par défaut) placé juste au-dessus de la Cuelist et **masqué en mode `🎬 Show`** ; tout le réglage MIDI matériel (`midi.inputDevice`, `midi.transport`) est persisté dans **`config/machine.json`** avec l'audio et le réseau, totalement indépendant des fichiers Cuelists (`.json`).
    - **Filtre de périphérique MIDI source** (filtrage `srcID` CoreMIDI) pour n'accepter que le contrôleur choisi et éviter tout déclenchement parasite.
    - **Apprentissage MIDI Transport (`▶ GO`, `◀ GO-BACK`, `Step +`, `Step -`, `■ Stop`, `🔇 Mute`)** avec **désaffectation individuelle (`✕`) ou totale (`🗑 Tout désaffecter`)** et **mode `Latch` (front montant / appui) ou `Toggle` (chaque bascule `0 ↔ 127`, idéal pédale mécanique)** par commande (et par Cue).
    - Nouvelle page modale **`📡 Messages OSC — IN & OUT`** (accessible depuis la Cuelist et l'Étape 5) regroupant toutes les destinations/routes **OUT** et les 8 commandes **IN** sur le port `57120` (incluant `/osc/mute`) avec copie en 1 clic.
  - **Bouton `📋 Copier fiche OSC`** dans l'Étape 5 : copie un tableau Markdown complet des destinations et adresses OSC actives pour l'équipe vidéo/lumière.
  - **Nouveau dossier [`examples/`](examples/README.md)** : patches récepteurs 0 dépendance pour **Max/MSP natif** ([`examples/maxmsp_receiver.maxpat`](examples/maxmsp_receiver.maxpat)), **Pure Data Vanilla** ([`examples/puredata_receiver.pd`](examples/puredata_receiver.pd)) et **SuperCollider** ([`examples/sc_osc_receiver.scd`](examples/sc_osc_receiver.scd)).
  - **Pré-vérification SuperCollider + FluCoMa** dans [`launch.command`](launch.command), nouveaux lanceurs **[`launch.sh`](launch.sh)** (Linux) et **[`launch.bat`](launch.bat)** (Windows), et détection d'interfaces réseau multi-OS dans [`sc/engine/machine_config.scd`](sc/engine/machine_config.scd).
- Vérification : `bash -n launch.command launch.sh`, `python3 -m json.tool` (incluant `examples/maxmsp_receiver.maxpat` & `config/machine.example.json`), `node --check`, audit HTML/DOM/i18n FR/EN (`ALL_STATIC_AUDITS_OK`, 608 clés) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **57/57 PASS**.

## [0.4.3] - 2026-12-03
### Préparation Release GitHub (`main` + `dev`), Nettoyage Dépôt & Documentation Complète
- **Nettoyage des fichiers obsolètes & isolation de la config machine** :
  - Suppression de l'ancien bundle cassé `dist/Analysis & Descriptors.app` et du générateur [`scripts/build_macos_app.sh`](scripts/build_macos_app.sh), ainsi que des fichiers `.DS_Store`.
  - Ajout de [`config/machine.example.json`](config/machine.example.json) (valeurs génériques `Auto` SR/buffer) et exclusion de `config/machine.json` dans [`.gitignore`](.gitignore) afin de ne jamais pousser les réglages locaux de carte son / IP sur GitHub (et robustesse de [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) sur clone neuf sans `config/machine.json`).
- **Documentation GitHub professionnelle** :
  - Création de [`README.md`](README.md) (présentation, architecture, prérequis, démarrage rapide, structure du projet, tests et workflow `main`/`dev`) et [`LICENSE`](LICENSE) (MIT).
  - Mise à jour de [`ARCHITECTURE.md`](ARCHITECTURE.md), [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md), [`docs/USER_GUIDE_EN.md`](docs/USER_GUIDE_EN.md), [`docs/osc-protocol.md`](docs/osc-protocol.md) et [`docs/cuelist-schema.md`](docs/cuelist-schema.md) (suppression des chemins privés et des références à l'ancienne mini-app ; ajout des specs `hwBus 1..128`, méta-descripteurs v2 et classifieur ML).
- **Branches Git** : renommage de `master` en `main` et création de `dev` alignée sur le même commit de référence (bascule sur `dev` pour la suite du développement).
- Vérification : `bash -n launch.command`, `python3 -m json.tool` (tous JSON), `node --check`, audit HTML/DOM/i18n FR/EN (`I18N_DOM_HTML_AUDIT_OK`, 538 clés) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **53/53 PASS**.

## [0.4.2] - 2026-12-03
### Clarification de l'Étape 5 (Destinations OSC + Messages/Routage) & Correctif Moniteur OSC
- **Correctif clic Moniteur OSC** (`ui/web/app.js`, `index.html`) : suppression du compteur temps réel `(N)` qui mutait le texte du bouton `Moniteur OSC ▾` à chaque paquet entrant (empêchant de refermer le moniteur sans mettre en pause). Le bouton bascule désormais instantanément (`▾` / `▴`) et un bouton direct **`✕ Masquer`** a été ajouté dans le bandeau du moniteur.
- **Suppression du compteur `X/s` sur les puces de destinations** (`ui/web/app.js`, `styles.css`) : retrait de l'indicateur `rateNow/s` (débit UDP en msg/s, source de confusion) et de la reconstruction DOM toutes les secondes de `#targets-bar`, rendant les boutons `ON/OFF` et `✎` parfaitement stables.
- **Normalisation visuelle de l'étape 5 en 2 blocs clairs** (`ui/web/index.html`, `styles.css`, `i18n.js`) :
  - **Destinations OSC (Machines & Applis)** : sous-titre explicatif (*Activez ON/OFF, ajoutez ou éditez ✎*), bouton `+ Destination OSC`, puces normalisées `[ON/OFF] Nom [Preset] IP:Port [✎]`.
  - **Messages & Routage OSC** : sous-titre explicatif (*Ouvrez/fermez ON/OFF = OSC Gate instantané, ajoutez ou éditez ✎*), bouton `+ Message / Route OSC`, liste des routes alignée sur la même grammaire `[ON/OFF] Adresse [✎]`.
  - Statistiques UDP déplacées discrètement en bas du tiroir Moniteur OSC (et toujours visibles dans la pilule `UDP XX msg/s` du bandeau).
- **Étape 1 (`1. Entrée Audio`) repliable (`▾ / ▸`)** (`ui/web/index.html`, `app.js`) : les 5 étapes (`1` à `5`) sont désormais toutes repliables transversalement (avec persistance `localStorage`) — replier `1` et `2` compacte la rangée du haut pour remonter directement les analyses et **5. Envois OSC** à l'écran.
- Vérification : `node --check` + audit HTML/DOM/i18n FR/EN (`I18N_DOM_HTML_AUDIT_OK`, 538 clés FR/EN).

## [0.4.1] - 2026-12-03
### Simulation Multi-Tranches Parallèle (16 Lecteurs Indépendants), Patch 1..128 Entrées & Logs Terminal en Anglais
- **Simulation multi-tranches indépendante (jusqu'à 16 fichiers simultanés)** (`sc/engine/ui_server.scd`, `ui/web/app.js`, `styles.css`) :
  - Ajout de `testSourceSel` par tranche côté moteur (`ui_server.scd`) et synchronisation automatique du menu `#test-mode-select` au changement de tranche focalisée : jouer `cello_pizz.wav` sur la Tranche 1 et `hihat_figure.wav` sur la Tranche 2 en parallèle conserve désormais la sélection propre à chaque tranche.
  - Badge visuel ambre (`🎵 fichier` / `🧪 Test`) sur les onglets de tranches et icône dans la grille des 16 tranches, plus contour ambre sur le sélecteur quand la tranche focalisée est en simulation.
- **Clarification 16 tranches de traitement ← 1..128 entrées physiques** (`sc/engine/machine_config.scd`, `ui/web/index.html`, `i18n.js`, `docs/USER_GUIDE.md`, `docs/USER_GUIDE_EN.md`) :
  - Plafond `numInputBusChannels` étendu à **128** avec options **`18` (Fireface UCX)**, `24`, `48`, `64` (Dante) et `128` (MADI / Dante 128) dans `⚙ Audio & Réseau`.
  - Explication explicite dans **Concepts & Usages**, **`? Aide`** (nouvelle fiche dédiée *Simulation multi-tranches*), les tooltips FR/EN et les guides FR/EN : toujours 16 tranches d'analyse simultanées max, mais n'importe quelle entrée physique `1..128` librement patchable sur n'importe quelle tranche (ex. `Tranche 1 ← In 38`).
- **Logs Terminal 100 % en anglais** (`launch.command`, `sc/main.scd`) : uniformisation de tous les messages CLI/terminal en anglais pour la distribution open-source internationale (l'interface web reste bilingue FR/EN).
- Vérification : `bash -n launch.command`, `node --check`, audit HTML/DOM/i18n (`I18N_DOM_HTML_AUDIT_OK`, 531 clés FR/EN) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) (incluant simulation parallèle simultanée de 2 fichiers WAV distincts sur les tranches 1 et 2) → **53/53 PASS**.

## [0.4.0] - 2026-12-03
### Module Optionnel de Classification de Timbres / Modes de Jeu (Small-Data ML Temps Réel, 0 Dépendance Externe)
- **Nouveau moteur ML SuperCollider pur `sclang`** (`sc/engine/ml_classifier.scd`, `dsp_manager.scd`, `meta_descriptors.scd`, `osc_router.scd`, `cuelist.scd`, `ui_server.scd`, `main.scd`) :
  - Vecteur perceptif 17 dimensions (**13 MFCC + Centroid, Spread, Flatness, Crest** FluCoMa), normalisation Z-score et classifieur **k-NN pondéré RBF adaptatif** avec lissage temporel (`smoothFrames`) et masquage des silences (`minLoudDb`).
  - **2 à 6 classes nommées** par tranche, entraînement quasi instantané (< 10 ms), sorties temps réel : **`mlClass`** (index gagnant), **`mlConf`** (confiance `0..1`), **`mlProbs`** (vecteur continu de probabilités) et **`mlProb0..5`** (faders scalaires par classe pour morphing vidéo/lumière ou Triggers Audio de Cue).
  - **OFF par défaut** (cocher la carte active automatiquement `mfccMel` & `spectral` ; mémorisé ON/OFF par Cue).
  - **Persistance complète dans la Cuelist (`.json`)** via `channels[ch]["mlModel"]` (aucun fichier externe, ré-entraîné automatiquement au chargement).
  - **Compaction des snapshots UI `/ui/state/snapshot`** (`sc/engine/ui_server.scd`) : ne sérialise sur UDP que les métadonnées UI des Cues et les 36 paramètres DSP de la tranche focalisée (les états complets de toutes les Cues et tranches restent intacts dans le moteur et dans le `.json`), empêchant tout dépassement de la limite UDP macOS (9 216 octets) avec de longues Cuelists ou 16 tranches actives.
- **Interface pédagogique Carte 7 (`7. Classification Timbre / Modes de jeu — ML`)** (`ui/web/index.html`, `styles.css`, `app.js`, `i18n.js`, `docs/USER_GUIDE*.md`) :
  - Bandeau de prédiction live (classe gagnante, confiance %, barres de probabilités temps réel), liste des classes éditables avec compteur de trames et bouton **`● Rec / ■ Stop`**, **`+ Classe`**, **`⚡ Entraîner`**, **`↺ Reset ML`**, réglages `Seuil Silence`, `Lissage probas`, `Voisins k`, groupe OSC **`8. Classification Timbre (ML)`**, bulles d'aide instantanées FR & EN, fiche `? Aide` et guides FR/EN.
- Vérification : `node --check`, audit HTML/DOM/i18n (`I18N_DOM_HTML_AUDIT_OK`) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) (incluant entraînement live sur `cello_pizz.wav` vs `hihat_figure.wav`, classification temps réel, émission OSC `/ch1/ml/class` et persistance JSON) → **52/52 PASS**.

## [0.3.2] - 2026-12-03
### Rappel & Interpolation Complets par Cue (Étapes 1 à 5 + Learn Persistant), Cuelist Complète en Edit & Documentation Learn Enrichie
- **Capture, rappel & interpolation complets des Cues (Étapes 1 à 5)** (`sc/engine/dsp_manager.scd`, `cuelist.scd`, `ui_server.scd`, `cues/example_show.json`) :
  - **Initialisation complète des 36 paramètres DSP** dans `dsp_manager.scd` : les Cues capturent désormais *tous* les paramètres (même non touchés), garantissant un retour exact lors des retours en arrière (`GO-BACK` / `Cue 1`).
  - **Étape 1 (Audio Input)** : `activeChannels` + patch physique `hwBus` par tranche active capturés et rappelés par Cue (sans jamais toucher `config/machine.json`).
  - **Étape 3 (Audio Analyses)** : toutes les 6 cases (`loudness`, `onset`, `pitch`, `spectral`, `mfccMel`, `meta`) et tous les réglages Méta-descripteurs (`metaOverrides`) capturés, rappelés et interpolés.
  - **Étape 4 (Conditionnement / Learn)** : bornes `inMin/inMax`, courbes, médian, lissage attaque/relâchement, inversion et `pitchConfThresh` sauvegardés dans le `.json` de la Cuelist (`exportProjectDict`) **et** mémorisés + interpolés par Cue (`conditioningOverrides`).
  - **Synchronisation UI fluide pendant et en fin de fade** (`ui_server.scd`) : `pushSnapshot` + `pushCondState` envoyés au rappel, à ~6 Hz pendant les fades longs et systématiquement à `t = 1.0`.
- **Affichage Cuelist complet en mode `Edit`** (`ui/web/styles.css`, `app.js`) : la limitation à 4 Cues avec autoscroll est désormais réservée exclusivement au mode **`🎬 Show`** ; le mode **`✎ Edit`** affiche toute la Cuelist sans coupure.
- **Documentation Learn clarifiée & édition manuelle `Borne Min / Max`** (`ui/web/index.html`, `app.js`, `i18n.js`, `docs/USER_GUIDE*.md`) : explique clairement que Learn est un calibrage statistique `p05/p95` (et non du Machine Learning), persistant dans la Cuelist, éditable à la main (`inMin`/`inMax` dans `Courbe & Lissage ▾`) et rappelé/interpolé par Cue.
- Vérification : `python3 -m json.tool`, `node --check`, audit i18n FR/EN + DOM (`I18N_DOM_HTML_AUDIT_OK`) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) (incluant test complet de capture/rappel/fade des étapes 1 à 5 + persistance Learn) → **49/49 PASS**.

## [0.3.1] - 2026-12-03
### Refonte Ergonomique Mode Edit : Rack Tranches Unifié, Étapes 1→2 Côte à Côte, Étapes 4 & 5 Pleine Largeur & Sections Repliables Transversales
- **Rack unifié `Tranches d'analyse` + `16 Tranches`** (`ui/web/index.html`, `styles.css`, `i18n.js`) : regroupés dans un panneau unique avec titre agrandi (`15px`), indication claire *« Cliquez sur une tranche pour afficher et éditer ses paramètres ci-dessous »* et grille des 16 tranches ouverte par défaut.
- **Étapes `1. Entrée Audio` → `2. Prétraitement` côte à côte** (`top-flow-split`, même largeur & même hauteur quand dépliées) avec une flèche **`→`** entre les deux pour matérialiser le flux gauche → droite avant le graphe et l'étape 3.
- **Étapes `4. Conditionnement (Learn)` et `5. Envois OSC` en pleine largeur empilées (`3 ↓ 4 ↓ 5`)** : reflète exactement la chaîne sérielle réelle (`scsynth` → `conditioning` → `osc_router`) tout en donnant un espace confortable au tiroir `Courbe & Lissage` (3 colonnes), aux routes OSC et au Moniteur OSC.
- **Sections `2`, `3`, `4` et `5` repliables transversalement (`▾` / `▸`)** (`ui/web/app.js`, `styles.css`) : bouton triangle bien visible dans chaque en-tête, état partagé sur les 16 tranches et mémorisé dans `localStorage` (`ad_collapsed_stages`) ; cliquer sur un bloc du Schéma SVG déplie automatiquement la section ciblée.
- Vérification : `node --check` + audit i18n FR/EN & DOM (`I18N_AND_DOM_AUDIT_OK`).

## [0.3.0] - 2026-12-03
### Méta-Descripteurs Musicaux de Haut Niveau v2 (Énergie, Phrasé/Silence, Groove, Geste Mélodique, Tonalité/Flux & Ensemble Multi-Tranches)
- **Moteur méta-descripteurs v2 en pur `sclang` (0 dépendance externe)** (`sc/engine/meta_descriptors.scd`, `osc_router.scd`, `ui_server.scd`) :
  - **Énergie musicale globale** : `musicalEnergy` (*Arousal* composite : 40 % volume + 25 % vitesse + 20 % brillance + 15 % flux timbral).
  - **Phrasé & Silence** : `phraseActive` (0/1), `phraseDuration` (0..1 / s), `silenceDuration` (0..1 / s), `dutyCycle` (staccato ↔ legato), configurables via `phraseThreshDb` et `phraseHoldSec`.
  - **Rythme & Groove** : `rhythmicRegularity` (`1 - speedVariance`, pulsation régulière ↔ rubato).
  - **Geste mélodique** : `melodicContour` (↗ / ↘), `pitchRange` (ambitus en demi-tons), `pitchStability` (note droite ↔ vibrato/glissando).
  - **Couleur & Texture** : `tonality` (note pure ↔ souffle/bruit) et `timbreFlux` (vitesse de mutation timbrale, enrichi par delta MFCC quand actif).
  - **Ensemble multi-tranches (1..16)** : `ensembleVoices` (Solo ↔ Tutti), `ensembleEnergy` et `ensembleDensity` sur l'ensemble des tranches actives.
  - Tous routables en **OSC** (`+ Route OSC`, groupes `6. Méta-descripteurs musicaux` & `7. Ensemble`) et utilisables comme **Triggers Audio conditionnels** dans l'éditeur de Cue (ex. `silenceDuration > 3.0`, `musicalEnergy > 0.85`).
- **Interface pédagogique & retour temps réel** (`ui/web/index.html`, `styles.css`, `app.js`, `i18n.js`, `docs/USER_GUIDE*.md`) :
  - Bandeau live coloré directement dans la carte **6. Méta-descripteurs** (`/ui/telem/meta` à 15 Hz : barre *Énergie*, badge *▶ PHRASE / ⏸ SILENCE*, *Groove*, *Mélodie*, *Tonal*, *Flux*, *Ensemble*) + `Meta E:XX%` dans le HUD du graphe.
  - Bulles d'aide flottantes instantanées FR & EN sur chaque indicateur et réglage, guide détaillé dans le tiroir `⚙`, la modale `? Aide` et les guides FR/EN.
- Vérification : `node --check`, audit i18n FR/EN + DOM (`I18N_AND_DOM_AUDIT_OK`) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) (incluant `/ui/telem/meta` + réglages `phraseThreshDb`/`phraseHoldSec` + routage `musicalEnergy`) → **47/47 PASS**.

## [0.2.9] - 2026-12-03
### Bulles d'Aide Pédagogiques Instantanées (FR & EN) sur Tous les Paramètres de Contrôle
- **Bulles d'aide flottantes instantanées (`#ad-tooltip`)** (`ui/web/index.html`, `styles.css`, `app.js`) : remplacement du tooltip natif lent par une bulle thématisée réactive (~140 ms, repositionnée automatiquement dans l'écran) + soulignement pointillé subtil sur chaque libellé de paramètre documenté.
- **Couverture complète FR & EN en langage clair** (`ui/web/i18n.js`, `index.html`) : ajout et enrichissement de plus de 65 bulles d'aide détaillées sur tous les paramètres de contrôle (Étapes 1 à 5 + modales Route/Destination) — notamment *Hystérésis Gate* et *Hystérésis de réarmement*, *Fast/Slow Ramp*, *Plancher Floor*, *Métriques spectrales*, *Filter Size*, *Min Slice*, *Frame Delta*, *Antibis*, *Probabilité*, *Délai Snapshot*, *Seuil S&H Pitch*, *MFCC c1..c13 vs c0..c12*, *Courbes*, *Filtre médian*, *Lissage Attaque/Relâchement*, *Bang/Gate/Toggle*, *Plafond Hz* et *Deadband*.
- Vérification : `node --check` + audit i18n FR/EN & DOM (`I18N_AND_DOM_AUDIT_OK`).

## [0.2.8] - 2026-12-03
### Correctif Lecture `audio_samples/` + Modèle Natif `SC Pitch` (Autocorrélation + Médian 7) & `FluidPitch` 2048
- **Correctif dossier `audio_samples/`** (`sc/engine/ui_server.scd`) : `~samplesDir` ne dépend plus de `thisProcess.nowExecutingPath` (qui valait `nil` dans la `Routine` de démarrage de `sc/main.scd`), mais est dérivé de `~cuesDir.dirname +/+ "audio_samples"`. Les fichiers `.wav`/`.aiff` déposés dans `audio_samples/` sont désormais détectés immédiatement au démarrage et sur `↻`.
- **Lecture directe à la sélection** (`ui/web/app.js`) : choisir un fichier de `audio_samples/` dans le menu Test lance automatiquement sa lecture silencieuse dans la tranche (cliquer `Test ON` coupe et revient à l'entrée physique).
- **Suivi de hauteur amélioré & nouveau modèle natif SC** (`sc/synthdefs/ad_synthdefs.scd`, `ui/web/index.html`, `i18n.js`) :
  - **`SC Pitch` (`pitchAlgo = 3`)** : intégration de `Pitch.kr` (autocorrélation native SuperCollider + filtre médian 7 trames + clarté continue `clar: 1` + filtrage `minFreq`/`maxFreq` live).
  - **`FluidPitch` (Cepstrum / HPS / YinFFT)** : fenêtre portée à **`2048` échantillons** (`hopSize: 512`, `maxFFTSize: 4096`) pour résoudre proprement les graves (violoncelle/basse jusqu'à ~47 Hz).
  - **Détection automatique de `Tartini.kr`** (`pitchAlgo = 4`) si `SC3-plugins` est installé.
- Vérification : `node --check`, audit i18n FR/EN + DOM (`I18N_AND_DOM_AUDIT_OK`) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) (incluant `SC Pitch` + découverte et lecture relative de `audio_samples/`) → **45/45 PASS**.

## [0.2.7] - 2026-12-02
### Bandeau Supérieur Clarifié (2 Rangées), Nouveau Titre Principal & Modale Concepts / Usages Enrichie
- **Nouveau titre principal bilingue** (`ui/web/index.html`, `i18n.js`) : **« Analyse Audio, Descripteurs & Connexion Inter-Applis »** / **« Audio Analysis, Descriptors & Inter-App Connection »** (remplace le nom technique du dépôt dans l'en-tête).
- **Bandeau supérieur réorganisé en 2 rangées lisibles** (`ui/web/index.html`, `styles.css`) :
  - **Rangée 1** : Titre & projet à gauche · Télémétrie moteur (Audio, SR, CPU, UDP, statut) + `⏻ Arrêter Moteur` à droite.
  - **Rangée 2 (grille 3 zones)** :
    - **Gauche** : `[FR | EN]` → `[ⓘ Concepts & Usages]` → `[? Aide]`.
    - **Centre (agrandi & mis en avant)** : `[✎ Edit | 🎬 Show]`.
    - **Droite** : `[⚙ Audio & Réseau]` (agrandi et surligné) → `[Graphes : ON/OFF]` → `[Schéma : ON/OFF]` → `[Thèmes]` tout à fait à droite.
- **Modale `ⓘ Concepts & Usages` enrichie (FR & EN)** (`ui/web/index.html`, `i18n.js`) : nouvelle section d'introduction claire expliquant les usages attendus des scripts (analyse audio temps réel dédiée, interopérabilité inter-applications OSC, conduite séquentielle de spectacle, fiabilité scénique headless).
- Vérification : `node --check` + audit i18n FR/EN & DOM (`I18N_AND_DOM_AUDIT_OK`).

## [0.2.6] - 2026-12-02
### Ergonomie Edit/Show : Placement Dual du Graphe, Palette Bleu / Bleu Clair / Jaune, 16 Tranches Ouvertes par Défaut & Flèches de Flux Audio
- **Placement adaptatif du graphe (avec ON/OFF persistant)** (`ui/web/index.html`, `styles.css`, `app.js`) :
  - En mode **Edit**, le graphe indicatif reste placé **entre les étapes 2 (Prétraitement) et 3 (Analyses)** — et non au-dessus de la Cuelist.
  - En mode **Show**, le graphe est reporté **en haut de la Cuelist** juste au-dessus du bandeau Active/Next.
  - Bouton **`Graphes : ON/OFF`** actif et persistant (`localStorage`) dans les deux modes, sans espace vide lorsqu'il est masqué.
- **Contraste Cue Active Bleu / Bleu clair & Next Jaune** (`ui/web/styles.css`, `i18n.js`) :
  - Bandeau supérieur de la Cue active en **bleu** (`--accent`), ligne active dans la Cuelist en **bleu clair** (`#7dd3fc` / `#bae6fd`, adapté aussi au thème clair OP-1), Cue Next maintenue en **jaune/ambre**.
- **Tiroir `+ Gérer les 16 tranches` ouvert par défaut** (`ui/web/index.html`, `app.js`) : les 16 tranches sont immédiatement visibles au lancement, tout en restant repliables (état mémorisé dans `localStorage`).
- **Lisibilité du flux audio** (`ui/web/index.html`, `styles.css`) : titres des sections 1–5 agrandis (`15px`, pastilles numérotées `24px`) et ajout de **flèches de chemin audio** (`↓` entre les étapes 1 → 2 → Graphe → 3 → 4/5, et `→` entre 4 et 5).
- Vérification : `node --check`, audit i18n FR/EN + DOM (`I18N_AND_DOM_AUDIT_OK`).

## [0.2.5] - 2026-12-02
### Séquentiel Cuelist Façon D::Light, Graphe En Haut De La Cuelist, Fenêtre 4 Cues & Documentation Pédagogique Enrichie
- **Graphe indicatif placé en haut de la colonne Cuelist** (`ui/web/index.html`, `styles.css`, `app.js`) : toujours visible juste au-dessus de la liste des Cues en modes **Edit** et **Show** (pilotable via `Graphes : ON/OFF`), avec tracé actif dans les deux modes.
- **Fenêtre Cuelist 4 Cues + Autoscroll & Contraste Vert / Jaune** :
  - Hauteur calibrée sur **4 Cues visibles** avec `scrollIntoView` automatique à mesure que la Cue active avance.
  - Distinction visuelle franche façon D::Light : **Cue ACTIVE en Vert** (`ACTIVE`, bordure + fond vert) et **Cue NEXT en Jaune/Ambre** (`NEXT`, bordure + fond jaune) sur le bandeau et sur les lignes ; un clic sur une Cue la place en Next (jaune).
- **Séquentiel complet façon D::Light** :
  - **`▶ GO`** (`Espace`) : transition vers la Cue Next (jaune) avec son `fadeTime` (ou override).
  - **`◀ GO-BACK`** (`Shift+Espace`) : retour vers la Cue précédente en **fade inversé** (utilise le `fadeTime` de la Cue active).
  - **`⏮ Step -`** (`←`) / **`Step + ⏭`** (`→`) : saut immédiat **sans fade (`0 s`)**.
  - **`■ Stop`** (`Échap`) : arrêt des fades, auto-follows et triggers audio.
- **Documentation pédagogique grand public (FR & EN)** :
  - Encarts pédagogiques intégrés dans les sous-menus `⚙` de `5. MFCC & Bandes Mel` et `6. Méta-descripteurs`.
  - Modale **`? Aide`** enrichie (Séquentiel D::Light, 3 algorithmes d'attaque + Bang/Gate/Toggle, MFCC/MelBands & mode Snapshot).
  - Mise à jour complète de [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md) et [`docs/USER_GUIDE_EN.md`](docs/USER_GUIDE_EN.md).
- Vérification : `node --check`, audit i18n FR/EN (`I18N_V025_OK`) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **42/42 PASS**.

## [0.2.4] - 2026-12-02
### Modes `Edit` / `Show`, Moniteur OSC Page Auto-Clear & Valeurs Live (sans autoscroll), 7 Nouveaux Thèmes CSS (dont TouchOSC)
- **Moniteur OSC lisible sans autoscroll** (`ui/web/index.html`, `styles.css`, `app.js`, `i18n.js`) :
  - **Mode `Page (12 lignes · auto-clear)`** (défaut) : cadence plafonnée à ~6/s pour le continu (immédiat pour les onsets/pings/one-shots), remplit 12 lignes fixes de haut en bas puis efface et recommence sans jamais scroller.
  - **Mode `Valeurs Live`** : 1 ligne fixe par `[cible] /adresse` mise à jour sur place avec compteur de paquets (`×N`).
- **Modes `✎ Edit` | `🎬 Show`** dans la barre supérieure (persistés dans `localStorage`) :
  - Le mode **Show** masque toute la colonne d'édition droite, centre et agrandit la **Cuelist** avec aperçu *Active* + *Suivante*, barre de fade, transport élargi, mini-bargraphes des tranches actives (lecture seule) et verrouillage des actions destructives (`🗑`, `✕`, `✎`, `↑`/`↓`).
- **7 nouveaux thèmes CSS (12 thèmes au total)** : ajout de **TouchOSC** (noir OLED, bordures franches 2px rouge/cyan/vert), **Synthwave 80s**, **OP-1 (Clair)**, **Cyberpunk**, **Matrix CRT**, **Matcha Studio** et **Game Boy LCD** (100 % CSS natif + palette Canvas synchronisée).
- Vérification : `node --check` + audit i18n FR/EN (`I18N_V024_OK`) + suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **42/42 PASS**.

## [0.2.3] - 2026-12-02
### Comportements Onset (Bang / Gate 1→0 / Toggle), Menu Route Normalisé 1–6, Graphe Enrichi (dB / Pitch / Meta / MFCC) & Lecteur Audio Test
- **Fiabilisation & comportements d'attaque (`onsetBehavior`)** (`sc/engine/osc_router.scd`, `cuelist.scd`, `ui_server.scd`, `ui/web/`) :
  - Normalisation automatique côté moteur (`source == "onset"` → `mode = \onset`) pour garantir qu'une route Onset ne soit jamais silencieuse par erreur de mode.
  - 3 comportements configurables par route Onset : **`Bang (1)`** (Max, QLab, séquenceurs), **`Trigger / Gate synthé (1 → 0)`** avec durée `pulseMs` réglable (`10..2000 ms`, idéal Resolume/TouchDesigner/DMX), et **`Toggle (0 ↔ 1)`** (sauvés dans les Cuelists JSON).
- **Rappel clair sur `OSC Gate ouvert` & mise en pause réelle** (`sc/engine/osc_router.scd`, `dsp_manager.scd`, `cuelist.scd`, `ui/web/`) :
  - Décocher un module d'analyse sur une tranche met effectivement en pause ses routes OSC et bloque les onsets fantômes.
  - Note explicative + alerte live dans la modale Route OSC et badges **`⏸ Tranche OFF`** / **`⏸ Analyse OFF`** dans la table des routes.
- **Normalisation 1–6 de l'ordre & des noms** entre les cartes d'analyse de la page principale et le menu `#rt-source` de la modale Route OSC (`1. Volume / Loudness`, `2. Enveloppe & Attaques`, `3. Hauteur / Pitch`, `4. Spectre & Timbre`, `5. MFCC (13) & Bandes Mel (16)`, `6. Méta-descripteurs`).
- **Graphe indicatif normalisé & enrichi** (`sc/engine/ui_server.scd`, `ui/web/app.js`, `index.html`, `styles.css`) :
  - Échelle **dB** sur l'axe gauche + HUD live (`Vol dB`, `Pitch Note · MIDI · Hz`, `Centroid MIDI`, `Meta evts/s · BPM · ↗/↘`) filtré uniquement selon les analyses actives ; suppression des onsets fantômes quand le module est OFF.
  - **Méta-descripteurs** : tracé conjoint de la vitesse (`speed`) et de la tendance moyenne (`loudMean` en pointillé) pour rester visible même sur sons tenus.
  - **MFCC (13) & Bandes Mel (16)** : paramètres FluCoMa exposés (`mfccMinFreq`, `mfccMaxFreq`, `mfccStartCoeff`, `melScale`), flux `/ui/telem/mfcc` (15 Hz) et graphe en barres dédié (`#mfcc-canvas`) affiché automatiquement quand MFCC est ON.
- **Documentation enrichie sur `4. Spectre & Timbre`** (glossaire clair dans le sous-menu `⚙` expliquant Centroid, Spread, Flatness, Rolloffs, Crest, Novelty et ses 5 algorithmes).
- **Lecteur de fichier audio test silencieux** (`sc/synthdefs/ad_synthdefs.scd` `\ad_file_player`, `dsp_manager.scd`, `ui_server.scd`, dossier [`audio_samples/`](audio_samples/README.txt)) : lit en boucle tout `.wav`/`.aif`/`.aiff` déposé dans `audio_samples/` directement depuis le menu Test de l'étape 1.
- Vérification : audit i18n (`I18N_V023_OK`), `node --check`, `py_compile`, JSON (`json.tool`) et suite E2E live isolée [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **42/42 PASS** (incluant onset `pulse` 1→0, télémétrie MFCC 30 floats et lecture WAV 440 Hz → 69.10 MIDI).

## [0.2.2] - 2026-12-02
### Traduction Intégrale FR/EN (Menus, Modales, Pop-ups & Toasts) + Formatage OSC Sémantique Automatique
- **Couverture i18n FR/EN à 100 %** (`ui/web/i18n.js`, `index.html`, `app.js`) :
  - Annotation complète de tous les menus déroulants (`<option>` / `<optgroup>`), tooltips (`data-i18n-title`), paramètres DSP/FluCoMa, modales (*Audio & Réseau*, *Route OSC*, *Destination*, *Éditeur de Cue*, *Concepts & Sources*, *Aide*), boîtes `prompt`/`confirm`, messages d'alerte AoIP et toasts côté moteur via `window.AD_TRANSLATE_BACKEND`.
  - Audit automatisé confirmant 0 clé manquante entre FR et EN et 0 chaîne française codée en dur résiduelle dans `app.js`.
- **Formatage OSC sémantique et dynamique par paramètre** (`ui/web/app.js`) :
  - Slugs OSC propres par descripteur (`SOURCE_OSC_SLUGS`) : ex. `mfcc` → `/ch1/mfcc` (ou `/max/ch1/mfcc`, `/td/ch1/mfcc`, `/composition/layers/1/video/mfcc`), `mel` → `/ch1/mel`, `pitchMidi` → `/ch1/pitch/midi`, `loudnessDb` → `/ch1/loudness`, `onset` → `/ch1/onset`, mode snapshot → `.../snap/<slug>`.
  - Mise à jour automatique de l'adresse OSC dès qu'on change le paramètre, la tranche, le mode ou la destination (y compris lors de l'édition d'une route existante, sauf si l'utilisateur a saisi une adresse manuellement) + synchronisation automatique du mode d'envoi sur *Attaque* lorsqu'on sélectionne `onset`.
- Vérification : audit i18n Node (`I18N_AUDIT_OK`), `node --check ui/web/i18n.js ui/web/app.js` OK, et suite E2E live [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **39/39 PASS**.

## [0.2.1] - 2026-12-02
### Paramètres Complets d'Analyse / Enveloppe / FluCoMa, Moniteur OSC Fiabilisé, Détachement UI & Thèmes DAW
- **Exposition complète des réglages DSP, Enveloppe & FluCoMa** (`sc/engine/ui_server.scd`, `ui/web/index.html`, `app.js`, `i18n.js`) :
  - **Prétraitement (`⚙ Gate / HPF ▾`)** : `hpfBypass`, `gateHystDb`, `gateAttackMs`, `gateReleaseMs`.
  - **Enveloppe & Détection d'Attaques** : Mode 0 (*Zéro-latence*) enrichi avec **`slideAttackMs`** (0.1–250 ms), **`slideDecayMs`** (1–2000 ms) et **`grainerHyst`** ; Mode 1 (`FluidAmpSlice`) complet (`ampOnThresh`, `ampOffThresh`, `ampFloor`, `ampHpf`, `ampFastUp`/`Down`, `ampSlowUp`/`Down`) ; Mode 2 (`FluidOnsetSlice`) complet (`onsetMetric` 0–9, `specThresh`, `specFilterSize`, `specMinSlice`, `specFrameDelta`) ; option partagée `onsetUseGate`.
  - **Volume, Pitch, Spectre, MFCC & Méta-descripteurs (`⚙`)** : `pitchAlgo` (YinFFT / HPS / Cepstrum), `pitchMinFreq`/`MaxFreq`, `specMinFreq`/`MaxFreq`, `noveltyAlgo`, `replyRate`, `snapshotDelayMs`, lissages attaque/relâchement en accès direct, plus nouvelle commande `/ui/cmd/meta/set` (`densityWindowSec`, `maxDensityHz`, `slewMs`, `history`, `ctrlWindowSize`). Tous les paramètres DSP restent automatiquement mémorisés/rappelés Cue-par-Cue.
- **Moniteur OSC corrigé & enrichi** (`sc/engine/ui_server.scd`, `ui/web/app.js`) :
  - Mise en buffer permanente des 50 derniers paquets `/ui/osc/log` même tiroir fermé + compteur en direct `Moniteur OSC (N) ▾` + message de diagnostic explicite lorsqu'aucun paquet n'est encore parti.
  - Ajout de la commande `/ui/cmd/osc/ping` et du bouton **`⚡ Ping Test`** pour vérifier immédiatement une destination et l'affichage du moniteur.
- **Interface 100 % détachable du moteur audio** (`scripts/build_macos_app.sh`, `ui/bridge/ws_osc_bridge.py`, `ui/web/`) :
  - Détachement `nohup` dans `ad-launcher` (`Analysis & Descriptors.app`) : fermer l'onglet ou la fenêtre du navigateur ne coupe jamais `scsynth`/`sclang`, et rouvrir `http://127.0.0.1:8080` ou l'app reconnecte instantanément sans coupure audio.
  - Clarification du bouton **`⏻ Arrêter Moteur`** (*Stop Engine*) + sécurisation anti-`NaN`/`Inf` dans `ws_osc_bridge.py`.
- **Sélecteur de 5 thèmes CSS orientés DAW** (`ui/web/styles.css`, `index.html`, `app.js`, persisté dans `localStorage`) : *Stage Dark*, *Ableton Live*, *Max / MSP* (avec grille modulaire), *FL Studio* et *Reaper*, avec synchronisation des couleurs du Canvas oscilloscope.
- Vérification : syntaxe Python/JS/JSON/Bash + `plutil -lint` OK ; reconstruction `dist/Analysis & Descriptors.app` OK ; suite E2E live [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **39/39 PASS** (incluant `slideAttackMs`/`slideDecayMs`, `/ui/cmd/meta/set`, `/ui/cmd/osc/ping` et fermeture/reconnexion WebSocket sans coupure).

## [0.2.0] - 2026-12-02
### Éditeur Visuel de Cue, Tiroir Conditionnement, Barre de Fade, Moniteur OSC, Guide EN & App macOS `.app`
- **Éditeur Visuel de Cue (`✎`) + Réorganisation (`↑`/`↓`) & Duplication (`⧉`)** (`sc/engine/cuelist.scd`, `sc/engine/ui_server.scd`, `ui/web/`) :
  - Nouvelles méthodes moteur `updateCueMetadata`, `moveCue`, `duplicateCue` exposées via `/ui/cmd/cue/edit`, `/ui/cmd/cue/move`, `/ui/cmd/cue/duplicate`.
  - Modale visuelle dédiée dans l'UI pour éditer sans toucher au JSON : `name`, `fadeTime`, `autoFollowSec`, `autoFollowTarget`, liste dynamique de **messages OSC One-Shot** (cible, adresse, arguments typés) et **Triggers audio conditionnels** (tranche, métrique, opérateur, seuil, `holdSec`, Cue cible).
- **Tiroir de Conditionnement par Descripteur (`Courbe & Lissage ▾`)** (`sc/engine/ui_server.scd`, `ui/web/`) :
  - Nouvelles commandes `/ui/cmd/cond/get`, `/ui/cmd/cond/set` et état `/ui/cond/state`.
  - Réglage fin par descripteur dans l'étape 4 : courbe (`lin`, `log`, `exp`, `inv`), inversion (`1 - x`), lissage asymétrique attaque/relâchement (ms), filtre médian (`1/3/5/7`), seuil S&H de confiance Pitch et affichage des bornes calibrées `[inMin .. inMax]`.
- **Barre de progression de Fade & Moniteur OSC en direct** (`sc/engine/cuelist.scd`, `sc/engine/ui_server.scd`, `ui/web/`) :
  - Flux `/ui/telem/fade` pilotant une barre de progression temps réel dans le bloc Cue active.
  - Tiroir repliable **`Moniteur OSC ▾`** (étape 5) affichant les 50 derniers paquets OSC sortants avec boutons **Pause** et **Effacer**.
- **Documentation bilingue complète & Bundle macOS `.app`** :
  - Création du guide utilisateur anglais [`docs/USER_GUIDE_EN.md`](docs/USER_GUIDE_EN.md) (relié dans *Concepts & Sources* et l'aide EN), mise à jour de [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md), [`docs/osc-protocol.md`](docs/osc-protocol.md) et [`ui/web/i18n.js`](ui/web/i18n.js).
  - Création du générateur de bundle macOS [`scripts/build_macos_app.sh`](scripts/build_macos_app.sh) produisant `dist/Analysis & Descriptors.app` (icône générée `AppIcon.icns`, `NSMicrophoneUsageDescription`, zéro fenêtre Terminal, logs dans `~/Library/Logs/analysis-and-descriptors.log`, `dist/` ignoré dans `.gitignore`).
- Vérification : syntaxe Python (`py_compile`), JS (`node --check`), JSON (`json.tool`), Bash (`bash -n`) et `plutil -lint` sur `Info.plist` OK ; suite E2E live [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **36/36 PASS** ; régression [`sc/tests/test_cuelist_osc.scd`](sc/tests/test_cuelist_osc.scd) → **24/24 PASS**.

## [0.1.1] - 2026-12-02
### Bilingue FR/EN, Bloc-Diagramme SVG Interactif & Fenêtre Concepts/Sources
- **Sélecteur bilingue `FR | EN`** en direct sans rechargement (`ui/web/i18n.js` + `ui/web/app.js`, persisté dans `localStorage`), traduisant toute l'interface, le schéma SVG, les analyses, les modales et la fenêtre Concepts/Sources.
- **Bloc-diagramme SVG interactif et masquable** (`Schéma : ON/OFF`, persisté dans `localStorage`) : affiche en temps réel le flux complet `Entrée (In X · kHz)` → `Prétraitement (Gain · HPF)` → `Analyses (6 puces allumées dynamiquement selon les modules cochés)` → `Conditionnement` → `Routeur OSC (msg/s)` + `Cuelist` ; clic sur un bloc = défilement + mise en surbrillance de la section correspondante.
- **Fenêtre `ⓘ Concepts & Sources`** : résume les fondements (architecture headless, unités perceptives dB/MIDI, OSC Gate vs DSP Bypass, anti-saturation UDP), liens externes vers **FluCoMa**, **FluCoMa-SC**, **SuperCollider** et **Data Knot**, plus liens directs en lecture seule vers la documentation et les fichiers sources `.scd` servis par `ui/bridge/ws_osc_bridge.py` (`/docs/*`, `/sc/*`, `/ARCHITECTURE.md`).
- Vérification : syntaxe Python (`py_compile`) & JS (`node --check` sur `i18n.js` et `app.js`) OK ; suite E2E [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **31/31 PASS**.

## [0.1.0] - 2026-12-02
### Refonte Tranche de Console, Dante 64 entrées, Cuelist Autonome & Réseaux AoIP/Data
- **Workflow visuel « Tranche de Console »** (`ui/web/index.html`, `styles.css`, `app.js`) :
  - Rééquilibrage graphique : **Cuelist compacte et autonome à gauche (~33 %)** et **Tranche d'analyse complète à droite (~67 %)** structurée en 5 étapes numérotées : `1. Entrée` → `2. Prétraitement` → `3. Analyses activables & documentées` → `4. Conditionnement Learn` → `5. Envois OSC & Contrôle UDP`.
  - **Renommage complet** : suppression du terme *Grainer* au profit de **« Enveloppe & Transitoires (Zéro-latence) »**, classé avec `FluidAmpSlice` et `FluidOnsetSlice` dans la section *Enveloppe & Détection d'Attaques*.
  - **Documentation intégrée** sur chaque famille d'analyse (`Loudness`, `Enveloppe & Attaques`, `Pitch`, `Spectre & Timbre`, `MFCC & Bandes Mel`, `Méta-descripteurs`).
  - **Graphe compact `ON` par défaut** (toujours masquable complètement via `Graphes : ON/OFF`), n'affichant **dynamiquement que les courbes et marqueurs des analyses cochées** sur la tranche focalisée.
- **Cuelist autonome & démarrage à vide** (`sc/main.scd`, `sc/engine/cuelist.scd`, `sc/engine/ui_server.scd`) :
  - Démarrage par défaut sur une Cuelist vierge (`0 Cue`) ; navigateur intégré **📂 Charger…** listant les fichiers `cues/*.json` (dont `example_show.json`), + **💾 Sauver**, **Enreg. sous…**, **🗑 Vider (Clear)**.
  - **Capture & rappel complet Cue-par-Cue** (`buildFullCueSnapshot` / `captureFullStateToCue`) : chaque Cue mémorise les tranches actives, les analyses cochées, les paramètres DSP/prétraitement et tous les OSC Gates.
- **Support Dante 16 / 32 / 64 entrées & Analyse pure (sans Audio Out)** (`sc/engine/dsp_manager.scd`, `sc/engine/machine_config.scd`) :
  - Capacité réglable `16 / 32 / 64` entrées physiques dans `config/machine.json` + patch libre **`Entrée physique 1..64`** sur chacune des 16 tranches d'analyse (`/ui/cmd/channel/hwbus`).
  - Suppression du sélecteur *Audio Out* dans l'UI (géré silencieusement pour l'horloge CoreAudio, zéro sortie audio = zéro risque de larsen).
- **Séparation réseau AoIP (Dante) vs Data (OSC) & Contrôle anti-saturation UDP** (`sc/engine/osc_router.scd`, `sc/engine/machine_config.scd`, `ui/web/`) :
  - Déclaration explicite de l'interface **AoIP / Dante** vs l'interface **Data OSC** dans `⚙ Audio & Réseau` avec détection de collision de sous-réseau et broadcast ciblé uniquement sur le sous-réseau Data.
  - **Compteur de débit UDP en direct** (`UDP X msg/s` total + par destination via `/ui/telem/udp`).
- Mise à jour complète de [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md) et [`docs/osc-protocol.md`](docs/osc-protocol.md).
- Vérification : syntaxe Python/JS/JSON OK ; suite E2E [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **28/28 PASS** ; régression [`sc/tests/test_cuelist_osc.scd`](sc/tests/test_cuelist_osc.scd) → **24/24 PASS**.

## [0.0.9] - 2026-12-01
### Ergonomie Régie/Novice, 96 kHz sans conflit, OSC Dynamique & Arrêt GUI
- **Support 96 kHz & cohabitation multi-applis** (`sc/engine/machine_config.scd`) :
  - Appariement automatique `outDevice = inDevice` lorsque la sortie est laissée sur *Auto* (évite qu'un haut-parleur interne 48 kHz bloque une interface 96 kHz comme `KT-USB` 24ch ou `Fireface UCX`).
  - Recommandation explicite de `sampleRate = 0` (*Auto — suivre la carte son*) pour éviter tout conflit d'horloge avec Max/MSP ou Ableton Live tout en tournant à 96 kHz quand la carte son est réglée à 96 kHz.
- **Refonte ergonomique orientée Régie / Novices** (`ui/web/index.html`, `styles.css`, `app.js`) :
  - **Cuelist au premier plan** (colonne principale spacieuse, gros boutons transport, `+ Nouvelle Cue`, `Mémoriser Gates`).
  - **Mode Régie (défaut)** vs **Mode Avancé** (masque les paramètres DSP techniques jusqu'au clic).
  - **Graphes `OFF` par défaut** : le Canvas disparaît complètement (`display: none`) lorsqu'il est désactivé ; seuls les canaux actifs sont affichés par défaut (`Voir les 16 canaux` en un clic).
- **Messages & destinations OSC dynamiques selon l'appli cible** (`sc/engine/osc_router.scd`, `cuelist.scd`, `ui_server.scd`, `ui/web/`) :
  - Commandes CRUD live `/ui/cmd/target/upsert`, `/ui/cmd/target/delete`, `/ui/cmd/route/upsert`, `/ui/cmd/route/delete`, `/ui/cmd/cue/add`, `/ui/cmd/cue/update_gates`, `/ui/cmd/cue/delete`.
  - Modales d'édition directe avec **presets par logiciel** (Resolume Arena/Avenue, TouchDesigner, Max/MSP, Millumin/MadMapper, Lumière/DMX, QLab/Chataigne, Personnalisé) générant automatiquement les adresses OSC tout en restant éditables librement.
- **Arrêt complet depuis la GUI** (`⏻ Quitter`) :
  - Commande `/ui/cmd/system/shutdown` → arrêt propre de `scsynth`, `sclang` (`0.exit`) et du bridge (`ws_osc_bridge.py`) après envoi de `/ui/system/goodbye` au navigateur.
- **Documentation utilisateur complète** : rédaction de [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md) + modale **`? Aide`** intégrée dans l'UI + mise à jour de [`docs/osc-protocol.md`](docs/osc-protocol.md).
- Vérification : test `KT-USB` à 96 kHz OK (`sampleRate=96000.0`) ; suite E2E [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) → **24/24 PASS** (incluant création dynamique Resolume, création de Cue live et arrêt complet `rc=0` du bridge et de `sclang`).

## [0.0.8] - 2026-12-01
### Robustesse du redémarrage audio (`sc/main.scd` & `sc/engine/ui_server.scd`)
- Correction du crash `ERROR: Message 'at' not understood` lors d'un changement de carte son / fréquence après un échec CoreAudio (ex. `96000 Hz` demandé sur un périphérique qui ne le supporte pas) :
  - Gardes `nil` ajoutés sur `dsp.getChannel(ch)` dans `rebootAudioFunc` (`sc/main.scd`) et `buildSnapshotDict` (`sc/engine/ui_server.scd`) + verrou anti-chevauchement `isRebooting`.
  - Remplacement de `server.waitForBoot` par un helper déterministe `bootAndWait` détectant les échecs CoreAudio précoces en < 1 s et déclenchant automatiquement un rollback vers la configuration audio précédente (puis défaut système macOS + Auto SR si nécessaire) avec toast d'erreur/restauration dans l'UI.
  - Réinitialisation de `config/machine.json` sur `sampleRate: 0` (Auto) par défaut.
- Vérification : test live sur changement valide (`BlackHole 64ch @ 48000 Hz`) + test d'échec provoqué (`KT-USB + Ucxblackhole @ 96000 Hz`) → rollback automatique confirmé (`PASS`, exit code 0).

## [0.0.7] - 2026-12-01
### Lanceur unique & Configuration Machine Locale (hors Cues)
- Création du lanceur macOS double-cliquable [`launch.command`](launch.command) (supporte `--no-browser` et `--headless`) : lit les ports dans `config/machine.json`, lance `sc/main.scd` + `ui/bridge/ws_osc_bridge.py`, ouvre automatiquement le navigateur et arrête proprement tous les processus sur `Ctrl+C` / `SIGTERM`.
- Création de la configuration machine locale [`config/machine.json`](config/machine.json) + moteur [`sc/engine/machine_config.scd`](sc/engine/machine_config.scd) strictement séparés des Cuelists (`cues/*.json`) :
  - Choix de la carte son d'entrée (`inDevice`) et sortie (`outDevice`) via `ServerOptions.inDevices` / `outDevices`.
  - Choix de la fréquence d'échantillonnage (`sampleRate` : Auto, 44.1 / 48 / 88.2 / 96 kHz) et buffer matériel (`hardwareBufferSize`), avec redémarrage à chaud de `scsynth` et restauration automatique de la Cue active (`rebootAudioFunc` dans `sc/main.scd`).
  - Découverte live des interfaces réseau macOS (`ifconfig` + `networksetup` : `lo0`, Wi-Fi, Ethernet) et overrides locaux IP/Port par cible OSC (`targetOverrides` + broadcast UDP `.255` + port de contrôle entrant) appliqués sans coupure audio et **jamais écrits dans les fichiers de Cues** (`baseHost`/`basePort` préservés dans `osc_router.scd` / `cuelist.scd`).
- Ajout de la modale **⚙ Audio & Réseau** dans l'interface web (`ui/web/index.html`, `styles.css`, `app.js`) et des commandes `/ui/cmd/machine/*` + `/ui/machine/info` dans `sc/engine/ui_server.scd` et `docs/osc-protocol.md`.
- Vérification : syntaxe bash/JSON/JS OK ; suite E2E [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py) enrichie → **19/19 PASS** (dont scan CoreAudio/réseau, override live port 9123 et preuve de non-fuite dans un fichier Cue sauvegardé) ; smoke-test démarrage/arrêt propre de `./launch.command --no-browser` OK.

## [0.0.6] - 2026-12-01
### Étape 5 — Interface HTML + Bridge WebSocket ↔ OSC
- Spécification complète du protocole OSC interne dans [`docs/osc-protocol.md`](docs/osc-protocol.md) (ports UDP `57121`/`57122`, commandes `/ui/cmd/*`, états `/ui/state/snapshot`, télémétrie `/ui/telem/*`, moniteur `/ui/osc/log`).
- Création du serveur OSC interne côté SuperCollider [`sc/engine/ui_server.scd`](sc/engine/ui_server.scd) et raccordement dans [`sc/main.scd`](sc/main.scd) :
  - `sclang` reste l'unique source de vérité (*single source of truth*), pousse les snapshots JSON compacts (< 8 Ko pour UDP macOS), la télémétrie 16 canaux (15 Hz), le canal focalisé (30 Hz), les impulsions d'attaque immédiates et le moniteur OSC sortant, tout en restant 100 % fonctionnel en mode headless sans navigateur.
- Création du micro-bridge local zéro-dépendance (Python 3 stdlib uniquement, RFC 6455 WebSocket + HTTP statique + encodeur/décodeur OSC 1.0 binaire) [`ui/bridge/ws_osc_bridge.py`](ui/bridge/ws_osc_bridge.py).
- Création de l'interface web sombre orientée scène sans framework dans [`ui/web/index.html`](ui/web/index.html), [`ui/web/styles.css`](ui/web/styles.css) et [`ui/web/app.js`](ui/web/app.js) :
  - Bandeau Cuelist (Prev / GO / Next / Stop, Fade override, Save JSON, Sync, raccourcis clavier, CPU `scsynth`).
  - Vue globale 16 canaux (bargraphes live, LED onset, statut DSP & blocs P/S/M, compteur d'OSC Gates ouverts, clic = Focus).
  - Vue Focus Canal : oscilloscope multi-courbes Canvas 60 fps découplé via `requestAnimationFrame`, lectures numériques perceptives (dB / MIDI / note / BPM / densité), contrôles DSP pré-traitement & 3 détecteurs d'attaque, bouton *Learn* (`p05`/`p95`), générateur de signal test intégré, Gates OSC du canal et moniteur OSC sortant en direct.
  - Inspecteur de Cue : liste cliquable des Cues, matrice globale de routage & Gates, destinations OSC (`targets`), *one-shots* et triggers audio.
- Ajout du test d'intégration bout-en-bout [`ui/bridge/test_bridge_e2e.py`](ui/bridge/test_bridge_e2e.py).
- Mise à jour de `ARCHITECTURE.md` (Étape 5 cochée).
- Vérification : syntaxe Python (`py_compile`) & JS (`node --check`) OK ; test E2E live complet (`python3 ui/bridge/test_bridge_e2e.py` : 15/15 PASS avec `sclang` + `scsynth` + bridge + client WebSocket/HTTP).

## [0.0.5] - 2026-12-01
### Étape 4 — Moteur Cuelist, Séquenceur & Routeur OSC (`sclang`)
- Création de [`sc/engine/json_io.scd`](sc/engine/json_io.scd) : parseur JSON typé (RFC 8259, préservant `Integer`/`Float`/`Boolean`/`Nil`/`String`/`Array`/`Dictionary`, contrairement à `parseYAML` qui convertit les scalaires en chaînes) + sérialiseur indenté déterministe.
- Création de [`sc/engine/osc_router.scd`](sc/engine/osc_router.scd) :
  - Destinations OSC nommées (`targets`) avec `maxRateHz` et `defaultDeadband`.
  - Matrice de routage (`routes`) par canal (`1..16`) et descripteur / méta-descripteur / vecteur / événement, avec **OSC Gate instantané** (0 ms de réveil, DSP chaud).
  - Protection anti-saturation sur les flux continus (`rt`) : **rate-limiting par cible** + **deadband (`send on change`)**.
  - **Contournement prioritaire** (latence minimale) pour les triggers d'attaque (`onset`), `snapshot` et messages *one-shot* de Cue (`sendOneShot`), + hook `onMonitor` pour l'UI.
- Création de [`sc/engine/cuelist.scd`](sc/engine/cuelist.scd) :
  - Chargement/sauvegarde JSON v1 (`schemaVersion: 1`) avec valeurs par défaut sûres.
  - Rappel de Cue (`go`, `nextCue`, `prevCue`, `stopSequencer`) : séparation stricte Gates OSC vs DSP Bypass granulaire, interpolation fluide sur `fadeTime` (30 Hz) pour paramètres numériques DSP / conditionnement / plages de routes, émission *one-shot* immédiate.
  - 4 sources de déclenchement : manuel, **OSC externe** (`/cue/go`, `/cue/next`, `/cue/prev`, `/cue/stop`, `/gate`, `/dsp/channel`, `/dsp/block`), **MIDI** optionnel (`MIDIdef.noteOn`/`program`), **auto-follow temporisé** (`autoFollowSec`), et **triggers conditionnels audio** (`audioTriggers` avec maintien continu `holdSec` et `cooldownSec`).
- Correction transverse des collisions de noms avec `Object` sur `Environment(know: true)` : renommage `free`/`stop`/`next`/`prev` → `cleanup`/`stopSequencer`/`nextCue`/`prevCue` dans `dsp_manager.scd`, `cuelist.scd` et tests.
- Ajout de [`docs/cuelist-schema.md`](docs/cuelist-schema.md), [`cues/example_show.json`](cues/example_show.json) (validé via `python3 -m json.tool`), [`sc/main.scd`](sc/main.scd) (point d'entrée 100 % headless) et [`sc/tests/test_cuelist_osc.scd`](sc/tests/test_cuelist_osc.scd).
- Mise à jour de `ARCHITECTURE.md` (Étape 4 cochée).
- Vérification : test audio/UDP OSC live (`sclang sc/tests/test_cuelist_osc.scd` → 24/24 PASS ; régression `test_conditioning_meta.scd` → 27/27 PASS ; `python3 -m json.tool cues/example_show.json` OK ; smoke-test boot headless `sc/main.scd` OK).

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
