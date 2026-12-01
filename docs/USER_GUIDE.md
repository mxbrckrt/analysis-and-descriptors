# Guide Utilisateur — `analysis-and-descriptors`

> **Public visé :** Régisseurs son/vidéo/lumière, artistes, opérateurs live et utilisateurs débutants — **aucune connaissance en SuperCollider ou en traitement du signal n'est requise**.

---

## 1. À quoi sert ce logiciel ?

`analysis-and-descriptors` écoute jusqu'à **16 entrées audio indépendantes** (micros, instruments, sorties de console, bus virtuels), analyse ce qui s'y passe en temps réel (volume, attaques, hauteur de note, brillance, densité rythmique…) et envoie ces informations en **OSC** vers vos autres logiciels (**Resolume**, **TouchDesigner**, **Max/MSP**, **Millumin**, **QLab**, consoles lumière DMX/OSC…).

Son rôle de **régie (Cuelist)** permet d'enchaîner des tableaux de spectacle (*Cues*) : à chaque Cue, certains paramètres s'ouvrent ou se coupent instantanément, d'autres font des transitions douces (*Fade*), et des ordres ponctuels (*One-Shots*) peuvent charger une scène vidéo ou un preset lumière.

---

## 2. Démarrer & Quitter Proprement

### Démarrer (1 seul double-clic)
Double-cliquez sur **`launch.command`** à la racine du projet (ou lancez `./launch.command` dans le Terminal).
Le lanceur démarre automatiquement :
1. Le moteur audio SuperCollider (`scsynth` + `sclang`).
2. Le micro-serveur web local.
3. L'interface dans votre navigateur (`http://127.0.0.1:8080`).

> **Astuce mode scène sans écran :** `./launch.command --headless` lance uniquement le moteur audio sans navigateur ni serveur web.

### Quitter proprement
Cliquez sur le bouton rouge **`⏻ Quitter`** en haut à droite de l'interface (et confirmez).
Cela arrête proprement SuperCollider (`scsynth` et `sclang`) ainsi que le serveur web en tâche de fond. Vous pouvez ensuite fermer l'onglet du navigateur.

---

## 3. Premier Réglage Machine (à faire une seule fois)

Cliquez sur **`⚙ Audio & Réseau`** en haut de l'interface.
Tous les réglages de cette fenêtre sont enregistrés dans **`config/machine.json`** — ils ne sont **jamais** sauvegardés dans vos fichiers de spectacle (`cues/*.json`). Vous pouvez donc échanger vos Cuelists entre deux ordinateurs sans casser votre configuration matérielle.

### A. Carte son & Fréquence d'échantillonnage (96 kHz & multi-applis)
1. **Carte son d'entrée** : choisissez votre interface audio (ex. *Fireface UCX*, *KT-USB*, *BlackHole 64ch*, *Micro MacBook Pro*).
2. **Carte son de sortie** : laissez **`Auto — identique à l'entrée (recommandé)`**. Comme ce logiciel fait de l'analyse pure et n'émet aucun son, caler la sortie sur la même carte que l'entrée évite que des haut-parleurs internes à 48 kHz bloquent une carte son professionnelle à 96 kHz.
3. **Fréquence d'échantillonnage** : laissez **`Auto — suivre la carte son (recommandé)`**.
   - **Pourquoi ?** Si d'autres applications audio tournent en même temps (Max/MSP, Ableton Live, console USB à 96 kHz), le moteur s'alignera automatiquement sur la fréquence déjà active dans *Configuration audio et MIDI* de macOS, sans créer de conflit d'horloge.
   - Si vous forcez une fréquence incompatible avec la carte son, le moteur détecte l'échec automatiquement et revient à la configuration précédente fonctionnelle.
4. Cliquez sur **Appliquer & Redémarrer Audio**.

### B. Interface réseau & Ports OSC
1. **Interface réseau machine** : choisissez votre carte réseau (`lo0` Localhost `127.0.0.1` si vos applis tournent sur le même Mac, ou Wi-Fi `en0` / Ethernet pour envoyer vers un autre ordinateur).
2. Utilisez les boutons rapides (**127.0.0.1**, **IP de l'interface**, **Broadcast .255**) ou éditez directement l'IP et le port de chaque destination (`video`, `audio`, `lights`).
3. **Accès Interface Web** : passez sur `Réseau local / Tablette (0.0.0.0)` puis relancez `launch.command` si vous souhaitez piloter la régie depuis un iPad ou un autre ordinateur sur le même réseau (`http://<IP-du-Mac>:8080`).
4. Cliquez sur **Appliquer Réseau OSC** (effet immédiat, **sans coupure audio**).

---

## 4. Comprendre l'Interface

L'interface s'ouvre par défaut en **Mode Régie** (épuré et centré sur la Cuelist) :

- **À gauche — La Cuelist (prioritaire)** :
  - Gros boutons **`◀ Précédente`**, **`▶ GO`**, **`Suivante ▶`**, **`■ Stop`**.
  - **Raccourcis clavier** : `Espace` ou `→` = Cue suivante ; `←` = Cue précédente.
  - **`Mémoriser Gates`** : enregistre dans la Cue active l'état actuel des boutons `ON/OFF` des routes OSC.
  - **`+ Nouvelle Cue`** : crée une nouvelle Cue à partir de l'état courant.
  - **`Sauver Cuelist`** (en haut à droite) : écrit vos modifications dans le fichier JSON du spectacle.
- **À droite — Entrées Audio & Envois OSC** :
  - Par défaut, seuls les **canaux actifs** sont affichés (cliquez **`Voir les 16 canaux`** pour tout voir ; double-clic sur un canal pour l'activer/désactiver).
  - Les **Graphes** sont **`OFF` par défaut** (totalement masqués). Cliquez **`Graphes : OFF → ON`** en haut uniquement quand vous voulez vérifier visuellement une courbe.
  - **Envois OSC & Destinations** : liste vos logiciels récepteurs et vos routes OSC actives.
- **Mode Avancé** (`Mode : Régie → Avancé`) :
  - Dévoile les réglages DSP fins par canal (algorithme d'attaque, seuils, `antibis`, probabilité, coupe-bas HPF, Noise Gate, bypass des blocs lourds Pitch/Spectral/MFCC) et le moniteur OSC en direct.

---

## 5. Calibrer une Source avec « Learn » (3 clics)

Chaque instrument ou micro a une dynamique différente. **Learn** calibre automatiquement les valeurs envoyées en OSC entre `0.0` et `1.0` sans aucun calcul manuel :

1. Cliquez sur le canal de l'instrument dans **Entrées Audio** (ex. `CH 1`).
2. Cliquez sur **`● Learn (Ch 1)`** (le bouton clignote en rouge).
3. Demandez au musicien de jouer pendant 5 à 10 secondes de sa nuance la plus douce à la plus forte, puis cliquez **`■ Stop Learn`**.

Le moteur calcule automatiquement les percentiles **5 % / 95 %** (ignorant les bruits parasites extrêmes) et calibre tous les descripteurs du canal.

> **Pas de micro sous la main ?** Cliquez sur **`Test OFF → Test ON`** pour injecter un signal synthétique interne silencieux et vérifier toute votre chaîne OSC.

---

## 6. Les Descripteurs Expliqués Simplement

| Nom dans l'interface | Ce que cela mesure concrètement | Idées d'utilisation |
| :--- | :--- | :--- |
| **Volume (Loudness)** | Puissance perçue du son (calibrée `0..1`). | Opacité vidéo, intensité lumineuse, taille d'objet. |
| **Attaque (Onset)** | Impulsion instantanée à chaque nouvelle note ou frappe (`1`). | Flash stroboscopique, déclenchement de clip, changement de caméra. |
| **Hauteur (Pitch MIDI)** | Note jouée (stabilisée contre les erreurs d'octave et maintenue pendant les silences). | Position verticale, teinte de couleur, pilotage d'un synthé. |
| **Brillance (Centroid)** | Caractère sourd (`0`) ↔ brillant/aigu (`1`). | Température de couleur (chaud ↔ froid), netteté/blur. |
| **Bruit (Flatness)** | Son pur/tonal (`0`) ↔ bruit/souffle/percussion (`1`). | Grain vidéo, dispersion de particules. |
| **Nouveauté (Novelty)** | Degré de changement brusque du timbre. | Glitch visuel, rupture de texture. |
| **Vitesse / Activité (`speed`)** | Densité de jeu (`0` = calme, `1` = jeu très dense), retombe doucement à `0` au silence. | Vitesse d'animation, déclenchement automatique d'une Cue "Climax". |
| **Tempo (BPM)** | Tempo estimé à partir de la régularité des attaques. | Synchronisation de LFO / effets. |
| **Tendance (`*_slope`)** | Indique si le volume ou la brillance monte (`> 0.5`) ou descend (`< 0.5`). | Détection de crescendo / decrescendo. |

---

## 7. Messages OSC Dynamiques selon le Logiciel Cible

Les logiciels vidéo/son/lumière attendent chacun des adresses OSC différentes :

1. **Déclarer votre logiciel récepteur** : cliquez **`+ Appli cible`** (ou **`✎`** sur une cible existante) et choisissez son preset :
   - **Resolume Arena / Avenue** (port 7000, adresses `/composition/layers/...`)
   - **TouchDesigner** (port 9000, adresses `/td/ch1/...`)
   - **Max/MSP / Pure Data** (port 8000, adresses `/max/ch1/...`, 100 Hz)
   - **Millumin / MadMapper** (port 5000, adresses `/millumin/...`)
   - **Lumière / Console DMX-OSC** (port 7000, adresses `/lights/...`, 30 Hz anti-saturation)
   - **QLab / Chataigne** (port 53000)
   - **Personnalisé**
2. **Créer ou éditer une route OSC** : cliquez **`+ Route OSC`** (ou **`✎`** sur une route existante) :
   - Choisissez le **Canal**, l'**Application cible**, le **Descripteur** et le **Mode** (*Continu*, *Impulsion d'attaque*, ou *Snapshot* figé à l'attaque).
   - L'**Adresse OSC** se génère automatiquement selon le preset du logiciel cible (bouton `↻ Auto selon appli cible`), et reste **totalement éditable à la main**.
   - Réglez éventuellement la plage de sortie (`Min` / `Max`, ex. `0.2` à `0.8`), ou cochez *Unité brute* pour envoyer directement en dB / MIDI / Hz.
3. **OSC Gate (`ON`/`OFF`) vs DSP Bypass** :
   - Le bouton **`ON`/`OFF`** d'une route est un **OSC Gate** : il coupe/ouvre l'envoi réseau en **0 ms** tout en gardant l'analyse audio chaude en arrière-plan.
   - Le **DSP Bypass** (en *Mode Avancé*) met en pause les calculs lourds (`Pitch`, `Spectral`, `MFCC`) sur les canaux inutilisés pour économiser le CPU.

---

## 8. Piloter la Cuelist depuis l'Extérieur (OSC)

Par défaut sur le port UDP **`57120`** (modifiable dans `⚙ Audio & Réseau`) :

- `/cue/go <id_ou_index> [fadeSec]` — Rappelle une Cue précise (ex. `/cue/go "cue_2_active"` ou `/cue/go 1`).
- `/cue/next [fadeSec]` — Passe à la Cue suivante.
- `/cue/prev [fadeSec]` — Revient à la Cue précédente.
- `/cue/stop` — Stoppe les fades, auto-follows et triggers audio en cours.
- `/gate <routeId> <0|1>` — Ouvre ou ferme instantanément une route OSC.

---

## 9. Dépannage Rapide

| Symptôme | Solution |
| :--- | :--- |
| **« Échec audio (… non supporté) »** | Ouvrez `⚙ Audio & Réseau`, mettez *Sortie* et *Fréquence* sur **Auto**, puis cliquez **Appliquer & Redémarrer Audio**. |
| **Conflit avec Max/MSP ou Ableton** | Vérifiez que *Fréquence* est bien sur **Auto** dans `⚙ Audio & Réseau` : le moteur suivra la fréquence déjà choisie dans macOS. |
| **Le logiciel cible ne reçoit rien** | Vérifiez que : (1) le bouton de la route est sur **`ON`**, (2) la destination cible est sur **`ON`**, (3) le port UDP correspond dans `⚙ Audio & Réseau`, (4) passez en *Mode Avancé* pour vérifier le *Moniteur OSC Sortant*. |
| **L'interface reste « HORS LIGNE »** | Fermez les fenêtres Terminal ouvertes et relancez `launch.command`. |
