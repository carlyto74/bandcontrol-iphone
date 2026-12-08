# BandControl pour iPhone

Client iPhone (SwiftUI + Bluetooth LE) compatible avec l'extension REAPER **[nikarh/reaper-bandcontrol](https://github.com/nikarh/reaper-bandcontrol)** (licence MIT).

## Contenu du projet

- **[BandControlKit](BandControlKit/)** : package Swift pur contenant le protocole complet (appairage Base32, HKDF/HMAC/ChaCha20-Poly1305 unicast & broadcast LEB128, framing, Protobuf, `ClientSession`, `BandState`, `FaderLaw`, `BleLink`, `TcpLink`) + tests unitaires sur les vecteurs officiels `test-vectors.json` + outil CLI `bandcontrol-cli`.
- **[BandControl_iPhone_Prototype/BandControl-iPhone](BandControl_iPhone_Prototype/BandControl-iPhone/)** : interface SwiftUI (Setlist, Mix IEM en dB, scanner QR code iOS, partage QR code au groupe, journal de diagnostic).
- **[ios/](ios/)** : configuration iOS (`project.yml` XcodeGen, `Info.plist` avec permissions Bluetooth LE / Caméra / arrière-plan `bluetooth-central`, icône `AppIcon`).
- **[.github/workflows/build-ios.yml](.github/workflows/build-ios.yml)** : compilation cloud automatique de `BandControl.ipa` et génération de la source `source.json` pour **SideStore** — sans installer Xcode sur le Mac.

---

## Générer `BandControl.ipa` sans Xcode (via GitHub Actions)

1. Crée un dépôt GitHub **public** (les runners macOS y sont gratuits) nommé par exemple `bandcontrol-iphone`.
2. Depuis ce dossier dans un Terminal, pousse le code sur GitHub :
   ```sh
   cd /Users/charles/Documents/Reaper/BandControlIphone
   git init -b main
   git add .
   git commit -m "feat: initial iPhone app and SideStore workflow"
   git remote add origin https://github.com/<TON_PSEUDO>/<TON_REPO>.git
   git push -u origin main
   ```
3. Sur GitHub, ouvre l'onglet **Actions** → clique sur **Build BandControl iOS (SideStore IPA)** → clique sur **Run workflow** (laisse *Publier une GitHub Release* coché).
4. Après ~3 minutes, ouvre l'onglet **Releases** de ton dépôt : tu y trouveras **`BandControl.ipa`** et **`source.json`**.

---

## Installer et partager au groupe avec SideStore (0 €)

### Option 1 : Source permanente SideStore (recommandée pour tout le groupe)
Chaque musicien ajoute **une seule fois** dans SideStore (*Sources → +*) l'URL :
```text
https://github.com/<TON_PSEUDO>/<TON_REPO>/releases/latest/download/source.json
```
BandControl apparaît ensuite dans SideStore avec un bouton **Installer**, puis **Mettre à jour** dès qu'une nouvelle version sort.

### Option 2 : Fichier `.ipa` direct
Télécharge `BandControl.ipa` depuis la Release GitHub (ou l'artifact Actions), envoie-le aux musiciens (AirDrop / WhatsApp / Drive) et ouvre-le dans SideStore pour le signer avec leur Apple ID gratuit.

### Premier test Bluetooth LE avec REAPER
1. Lance REAPER **normalement** sur ton Mac (assure-toi que l'icône `BandControl` est active dans la barre de menu macOS).
2. Dans REAPER : *Actions → BandControl: Pair phone...* (un QR code s'affiche).
3. Sur ton iPhone, ouvre **BandControl** → onglet **Connexion** → **Scanner le QR code REAPER**.
4. Une fois connecté, l'onglet **Connexion** permet aussi de cliquer sur **Partager le QR code au groupe** et de consulter/copier le **Journal de diagnostic** en cas de besoin.

---

## Tester sur le Mac (sans Xcode, via TCP)

```sh
# 1. Lancer REAPER avec le port TCP de debug
BANDCONTROL_TCP=127.0.0.1:47011 /Applications/REAPER.app/Contents/MacOS/REAPER

# 2. Lancer les tests unitaires du protocole
cd /Users/charles/Documents/Reaper/BandControlIphone/BandControlKit
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test

# 3. Ouvrir l'interface SwiftUI sur Mac
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift run BandControlApp
```
