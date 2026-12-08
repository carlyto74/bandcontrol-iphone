# BandControl iPhone — Application SwiftUI raccordée à `BandControlKit`

Ce dossier contient l'interface graphique SwiftUI de l'application iPhone (et macOS) raccordée au package officiel **[BandControlKit](file:///Users/charles/Documents/Reaper/BandControlIphone/BandControlKit)**.

## Fichiers
- **[BandControlApp.swift](file:///Users/charles/Documents/Reaper/BandControlIphone/BandControl_iPhone_Prototype/BandControl-iPhone/BandControlApp.swift)** : point d'entrée `@main` de l'application SwiftUI.
- **[BandControlStore.swift](file:///Users/charles/Documents/Reaper/BandControlIphone/BandControl_iPhone_Prototype/BandControl-iPhone/BandControlStore.swift)** : store `@MainActor` raccordé à `BandState`, `ClientSession`, `BleLink` (Bluetooth LE) et `TcpLink` (TCP pour Mac / Simulateur), avec mode démo hors-ligne réaliste.
- **[ContentView.swift](file:///Users/charles/Documents/Reaper/BandControlIphone/BandControl_iPhone_Prototype/BandControl-iPhone/ContentView.swift)** : interface à 3 onglets (*Setlist*, *Mon retour*, *Connexion*) utilisant la loi de fader `FaderLaw` (`-inf` à `+12.0 dB`), la sélection du bus IEM du musicien, les marqueurs de morceaux et l'appairage Base32 / URL `bandcontrol://`.

## Lancer l'application graphique directement sur ton Mac (sans Xcode !)
Comme `BandControlApp` est déclaré comme cible exécutable dans [Package.swift](file:///Users/charles/Documents/Reaper/BandControlIphone/BandControlKit/Package.swift), tu peux ouvrir la fenêtre SwiftUI directement sur ton Mac et la connecter en TCP (ou Bluetooth) à REAPER :

```sh
cd /Users/charles/Documents/Reaper/BandControlIphone/BandControlKit
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift run BandControlApp
```
