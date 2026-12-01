# AI & Agent Guidelines — `analysis-and-descriptors`

> **Audience :** Agents IA et développeurs intervenant sur ce projet.  
> **Auteur :** Max Bruckert  
> **Objectif :** Maintenir une architecture propre, temps réel, modulaire et fiable pour la scène et la composition interactive.

---

## 1. Contexte du Projet

`analysis-and-descriptors` est un outil d'analyse audio temps réel, séquenceur de Cuelists et routeur OSC construit autour de :
- **Backend DSP & Logique** : SuperCollider (`scsynth` + `sclang`) + **FluCoMa** (+ optionnellement SC3-plugins).
- **Frontend UI** : Interface **HTML / CSS / JS** découplée communiquant via un micro-bridge local **WebSocket ↔ OSC** (afin d'être lisible, moderne, pilotable en réseau local et facilement empaquetable pour distribution).

Avant toute modification :
1. Lire [ARCHITECTURE.md](ARCHITECTURE.md) et [CHANGELOG.md](CHANGELOG.md).
2. Vérifier `git status` pour partir d'un état propre.
3. Avancer **étape par étape** avec des commits locaux ciblés et vérifiés.

---

## 2. Invariants d'Architecture (À NE JAMAIS CASSER)

1. **Séparation stricte Moteur (`sc/`) ↔ Interface (`ui/`)** :
   - **Aucune logique DSP, de conditionnement, de Cuelist ou de routage OSC externe ne doit vivre dans le frontend HTML/JS.**
   - Toute action de l'interface (rappel de Cue, toggle d'un OSC Gate, édition d'un seuil, bouton Learn) envoie une commande OSC interne au moteur `sclang`.
   - Le moteur `sclang` est l'unique source de vérité (*single source of truth*) et pousse ses mises à jour d'état et de télémétrie vers l'UI.
   - Le moteur doit pouvoir tourner **100 % headless** (sans navigateur ouvert), piloté uniquement par OSC/MIDI ou par la Cuelist.

2. **Capacité 16 canaux & Séparation *OSC Gate* vs *DSP Bypass*** :
   - Le moteur doit supporter **16 canaux d'entrée audio indépendants** (`s.options.numInputBusChannels = 16`, indices 1..16 en UI/OSC, 0..15 côté bus SC).
   - Couper un descripteur dans une Cue doit d'abord fermer son **OSC Gate** (instantané, zéro latence de réveil, les fenêtres glissantes restent chaudes).
   - Sur 16 canaux simultanés, le **DSP Bypass** granulaire (par canal, et par bloc lourd comme Pitch / SpectralShape / MFCC) via `.run(false)` ou `ParGroup` (si `supernova`) est essentiel pour éviter de gaspiller du CPU sur les canaux inactifs.

3. **Protection du réseau OSC (Anti-Saturation)** :
   - Les flux continus doivent respecter le **rate-limiting par destination** (ex. 30–60 Hz par défaut pour la vidéo) et le **deadband (`send on change`)**.
   - Les **triggers d'attaque / onsets** et les **messages *one-shot* de Cue** contournent le rate-limiter continu pour partir avec une latence minimale.

4. **Compatibilité des fichiers de Cuelists (`.json`)** :
   - Tout fichier de Cue dans `cues/` doit inclure un champ `"schemaVersion"` (ex. `1`).
   - Ne jamais casser silencieusement le schéma JSON des Cues : documenter tout changement dans `docs/` et prévoir des valeurs par défaut à la lecture.
   - Valider tout JSON modifié ou généré avec `python3 -m json.tool <file> > /dev/null`.

5. **Unités perceptives cohérentes** :
   - Suivre la convention Data Knot / FluCoMa : amplitudes et flatness/crest en **dB**, hauteurs et barycentres/spread/rolloff en **MIDI** (échelle logarithmique) en interne avant normalisation `0.0 – 1.0`.

---

## 3. Environnement Local (macOS)

- **SuperCollider** : `/Applications/supercollider/SuperCollider.app`
  - Binaires CLI : `/Applications/supercollider/SuperCollider.app/Contents/MacOS/sclang` et `/Applications/supercollider/SuperCollider.app/Contents/Resources/scsynth`.
- **Extensions SuperCollider** : `~/Library/Application Support/SuperCollider/Extensions/` (destination pour **FluCoMa** et **SC3-plugins**).
- **Références locales (lecture seule — NE PAS modifier depuis ce repo)** :
  - Package Max *Data Knot* : `/Users/max/Documents/Max 9/Packages/Data Knot`
  - Détecteur `grainer.gendsp` : `/Users/max/Documents/__Taaaf/1-MaxMspPatches/Residences/SEVERAL-devs-master/GEN-patches/gendsp/grainer.gendsp`

---

## 4. Règles de Code & Qualité

- **SuperCollider (`sc/`)** :
  - Code modulaire, commentaires techniques concis en anglais ou français cohérent (ASCII dans les noms de symboles, clés JSON et adresses OSC).
  - Toujours gérer proprement le nettoyage des ressources (`CmdPeriod`, `ServerQuit`, libération des `Synth`, `Bus`, `OSCFunc`, `Routine`/`Task`).
  - Prévoir un mode de test sans carte son externe (ex. lecture de buffer audio ou signal synthétique de test) pour pouvoir vérifier les descripteurs et la Cuelist de manière reproductible.
- **UI HTML / CSS / JS (`ui/`)** :
  - Privilégier du code léger, lisible et sans dépendances lourdes inutiles (éviter d'introduire des frameworks complexes si HTML/CSS/JS natif + Canvas suffit).
  - Limiter le rafraîchissement visuel (ex. `requestAnimationFrame` découplé de la réception WebSocket) pour ne jamais bloquer le navigateur.

---

## 5. Workflow Git & Documentation

Ce dépôt utilise **Git en local uniquement** (ne jamais pousser vers un remote sans demande explicite de l'utilisateur).

1. Vérifier `git status` avant de commencer.
2. Après chaque jalon cohérent :
   - Vérifier la syntaxe des fichiers modifiés (SC / JSON / JS / Python).
   - Mettre à jour `CHANGELOG.md` (date, fichiers modifiés, résumé, niveau de vérification : statique vs test audio/OSC live).
   - Commiter localement avec un message clair :
     ```bash
     git add -A
     git commit -m "<scope>: <résumé concis>"
     ```
