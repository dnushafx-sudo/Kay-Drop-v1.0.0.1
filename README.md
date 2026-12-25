# KAY Drop

Free, open-source, **offline** file transfer between Windows and Android over your local Wi-Fi.
No ads, no accounts, no internet, no external servers. MIT licensed. A LocalSend-style app built with Flutter.

**Features:** automatic device discovery (UDP multicast + subnet-scan fallback) · files and whole folders
(no zipping) · text/URL sharing · Quick Save for trusted devices · optional PIN · TLS with self-signed
certificates and fingerprint pinning · dark/light theme · drag & drop on Windows.

## How it works

| Layer | Implementation |
|---|---|
| Discovery | UDP multicast `224.0.0.167:53317`. Each device announces `{alias, deviceType, fingerprint, port}` every 5 s; the IP comes from the packet's source address. Fallback: HTTPS probe of the local /24 subnet. |
| Transport | `shelf` HTTPS server on TCP `53317`. `GET /info`, `POST /prepare-upload` (offer, PIN, approval), `POST /upload` (raw file stream, one request per file). |
| Security | Self-signed RSA-2048 cert generated on first launch. Senders pin the receiver's SHA-256 certificate fingerprint. Upload tokens are random and single-use. PIN is stored salted+hashed, with 5-attempt rate limiting. Received paths are sanitised against path traversal. |
| Folders | Each file carries a `relativePath`, so the tree is recreated on the receiver. |

```
lib/
  main.dart               app + theme
  app_state.dart          wiring: peers, transfers, send logic, PIN retry
  models.dart             Device, FileMeta, TransferItem, constants
  util.dart               folder walking, safe paths, helpers
  services/               discovery, server, client, cert, settings
  ui/                     home shell, receive tab, send tab, settings, theme, dialogs
platform/android/         AndroidManifest.xml + MainActivity.kt (multicast lock)
scripts/                  setup.ps1, windows-firewall.ps1
.github/workflows/        optional CI builds (free on GitHub)
```

## What is new in 1.1
- **Verified transfers:** files travel in 8 MiB blocks with SHA-256 per block. The receiver writes `name.kdpart`, re-reads and verifies the whole file, and only then renames it. The sender shows "Done" only after that verified acknowledgement.
- **Resume and retry:** dropped connections are retried automatically (exponential backoff); failed transfers resume from the last verified block.
- **Big files:** bounded memory (a few MB), 20 GB+ supported. Android keeps transfers alive with a foreground service.
- **Queue and controls:** pause, resume, cancel, limits for parallel transfers, smoothed speed and ETA.
- **History:** exact failure reasons, filters, retry.
- **In-app updates** from GitHub Releases (checksum verified), Windows installer + portable zip.
- Docs: `docs/TESTING.md` (verification checklist), `docs/RELEASING.md` (signing keys, release steps).

> 1.1 uses protocol v2 and does not talk to 1.0.x apps: update both devices.

## 1. One-time tool setup (Windows, no Android Studio)

Run in PowerShell:

```powershell
winget install Git.Git
winget install Microsoft.VisualStudioCode
winget install EclipseAdoptium.Temurin.17.JDK
# C++ toolchain for the Windows build (Build Tools is enough, no full Visual Studio needed)
winget install Microsoft.VisualStudio.2022.BuildTools --override "--passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```

1. **Flutter SDK:** download the stable zip from https://docs.flutter.dev/get-started/install/windows ,
   extract to `C:\src\flutter`, and add `C:\src\flutter\bin` to your PATH.
2. **Android SDK without Android Studio:** download "Command line tools only" from
   https://developer.android.com/studio#command-line-tools-only and extract so that
   `C:\Android\cmdline-tools\latest\bin\sdkmanager.bat` exists. Then:

```powershell
setx ANDROID_HOME C:\Android          # reopen the terminal afterwards
C:\Android\cmdline-tools\latest\bin\sdkmanager.bat "platform-tools" "platforms;android-35" "build-tools;35.0.0"
flutter config --android-sdk C:\Android
flutter doctor --android-licenses     # answer y to all
```
3. **Developer Mode** (needed for plugin symlinks): `start ms-settings:developers` and switch it on.
4. In VS Code install the extensions **Dart** and **Flutter**.
5. Check everything: `flutter doctor -v` (an "Android Studio not found" warning is fine).

## 2. Create the platform folders and run

```powershell
cd kay_drop
.\scripts\setup.ps1          # flutter create + applies Android manifest/Kotlin + flutter pub get
code .                       # open in VS Code
flutter run -d windows       # or press F5 and pick "Windows" in the status bar
```

Android phone: enable *Developer options → USB debugging*, plug it in, then
`adb devices` and `flutter run -d <device-id>`. Wireless: `adb pair <ip:port>` / `adb connect <ip:port>`.

Test it: run on the PC and on the phone, both on the same Wi-Fi. Each should list the other under "Nearby devices".

## 3. Windows firewall and network

The first launch triggers a Windows Defender Firewall prompt: **tick "Private networks" and Allow**.
Or do it once from an **admin** PowerShell:

```powershell
.\scripts\windows-firewall.ps1
```

This opens TCP+UDP 53317 on Private/Domain profiles. Your Wi-Fi must be marked **Private**
(Settings → Network & internet → Wi-Fi → your network → Network profile type), otherwise Windows
blocks discovery.

Troubleshooting:
- Devices don't appear: router "AP/client isolation" is on, a VPN is active, or you're on a guest network. Use **Add by IP** (link icon) to test.
- Phone hotspot: works. Let the PC join the phone's hotspot.
- Press the refresh button on the Send tab to re-announce and rescan.

## 4. Android storage

- Sending: files chosen with the system picker need no permission.
- Receiving: by default files go to the app's own folder (`Android/data/com.kay.kay_drop/files`).
  Tap **Save to Downloads folder** or **All files access** (Settings) to enable `Downloads/KAY Drop`.
  Alternatively pick any folder in Settings.
- Keep the app open while receiving. Android may suspend background apps. (A foreground service is a good future addition.)

## 5. Build releases

```powershell
flutter build windows --release                # build\windows\x64\runner\Release\kay_drop.exe (+ DLLs, data\)
Compress-Archive build\windows\x64\runner\Release\* KAY-Drop-windows.zip

flutter build apk --release --split-per-abi    # build\app\outputs\flutter-apk\*.apk
```

Ship the whole `Release` folder on Windows, not only the `.exe`. The release APK is signed with the debug key by
default, which is fine for sideloading. For your own key see https://docs.flutter.dev/deployment/android#sign-the-app .

## 6. Push to GitHub (free)

```powershell
git init -b main
git add .
git commit -m "Initial commit: KAY Drop"

# Option A: GitHub CLI
winget install GitHub.cli
gh auth login
gh repo create kay-drop --public --source=. --remote=origin --push

# Option B: create an EMPTY repo on github.com (no README/license), then
git remote add origin https://github.com/<your-username>/kay-drop.git
git push -u origin main
```

Free automated builds + release files: tag a version and GitHub Actions (`.github/workflows/build.yml`) builds the Windows zip and APKs.

```powershell
git tag v1.0.0
git push origin v1.0.0
```

## Security notes

- Discovery packets are unauthenticated (same as LocalSend). A hostile device on your LAN could advertise
  a fake fingerprint, but it can't impersonate someone else's certificate. Use the PIN on shared/public Wi-Fi.
- Quick Save only auto-accepts devices you explicitly trusted, and only if the request comes from their known IP.
- Don't use on networks you don't trust, and don't expose port 53317 to the internet.

## Roadmap ideas

Android share-sheet receiving, background foreground-service, QR/clipboard images, resumable transfers, localisation.

## License

MIT, see `LICENSE`.
