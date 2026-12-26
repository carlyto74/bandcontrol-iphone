# reaper-bandcontrol (fork léger pour BandControl iPhone v0.4.0)

Basé sur [`nikarh/reaper-bandcontrol`](https://github.com/nikarh/reaper-bandcontrol) (licence MIT), avec deux ajouts rétrocompatibles au protocole :

1. **Armement des pistes (`REC ARM`)** : lecture/écriture de `I_RECARM` (`Track.rec_arm`, `TrackGain.rec_arm`, `SetTrackRecArm`).
2. **Précompte métronome natif REAPER (`1, 2, 3, 4`)** : lecture/écriture de `projmetroen` (`Transport.metronome`, `Transport.count_in_rec`, `Transport.count_in_play`, `SetMetronome`), avec coupure automatique du métronome REAPER après le décompte pour ne pas perturber une piste Clic dédiée.

## Installation sur macOS

1. Téléchargez `reaper_bandcontrol-macos-universal.dylib` depuis la dernière [GitHub Release](../../releases/latest).
2. Copiez le fichier dans :
   ```text
   ~/Library/Application Support/REAPER/UserPlugins/reaper_bandcontrol.dylib
   ```
   *(Remplacez l'ancien `reaper_bandcontrol.dylib` si présent ; l'app compagnon `BandControl.app` pour le relais Bluetooth reste inchangée.)*
3. Si macOS affiche un avertissement de quarantaine, autorisez le fichier :
   ```bash
   xattr -d com.apple.quarantine "$HOME/Library/Application Support/REAPER/UserPlugins/reaper_bandcontrol.dylib"
   ```
4. Relancez REAPER.
