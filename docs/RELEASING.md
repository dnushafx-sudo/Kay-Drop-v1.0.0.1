# Releasing KAY Drop

## 1. One-time: create the Android release keystore
Android only installs an update over an existing app if the new APK is signed with the SAME key as the
installed one. The CI debug key is random on every run, so without your own keystore every build has a
different signature and users must uninstall first (losing settings, history and paired devices).
Create the keystore ONCE and keep it forever (back it up somewhere safe; if you lose it you can never update installed apps again).

On any PC with a JDK (`winget install EclipseAdoptium.Temurin.17.JDK`):

```powershell
keytool -genkeypair -v -keystore kaydrop-release.jks -alias kaydrop -keyalg RSA -keysize 2048 -validity 10000
```
Remember the two passwords. Then make the Base64 text of the file:
```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("kaydrop-release.jks")) | Set-Clipboard
```

## 2. One-time: add GitHub secrets
Repository > Settings > Secrets and variables > Actions > New repository secret:

| Name | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | the Base64 text from above |
| `ANDROID_KEYSTORE_PASSWORD` | keystore password |
| `ANDROID_KEY_ALIAS` | `kaydrop` |
| `ANDROID_KEY_PASSWORD` | key password |

Optional: Settings > Secrets and variables > Actions > **Variables** > `SPONSOR_URL` (shows a "Support KAY Drop" row in the app).
Never commit the `.jks` file.

## 3. Every release
1. Edit `pubspec.yaml`: `version: 1.2.0+5` (name+build number; the build number must grow with every release).
2. Commit and push, then tag with exactly that version:
   ```powershell
   git tag v1.2.0+5
   git push origin v1.2.0+5
   ```
3. The workflow builds Windows (portable zip + installer) and Android (one APK per CPU type), creates
   `SHA256SUMS.txt` and publishes a GitHub Release. The tag must equal `v<pubspec version>`, otherwise the build stops.

Release assets (the in-app updater depends on these names):
`KAY-Drop-<ver>-android-<abi>.apk`, `KAY-Drop-<ver>-windows-portable.zip`, `KAY-Drop-Setup-<ver>.exe`, `SHA256SUMS.txt`.

## Windows: installer vs portable
- **Installer** (`KAY-Drop-Setup-<ver>.exe`): per-user install into `%LOCALAPPDATA%\Programs\KAY Drop`, no admin needed. Updates run the new installer silently (it closes the old app, replaces the files, starts the app again).
- **Portable zip**: unzip anywhere writable. The updater closes the app, a helper script copies the new files over the old ones and restarts it.
- Settings, paired devices and history live in `%APPDATA%` (outside the program folder), so replacing the program never touches them.

## Notes
- The Windows .exe is not code-signed: SmartScreen may warn. Free signing for open source: https://signpath.org
- Android needs "Install unknown apps" allowed for KAY Drop once (the app guides you).
