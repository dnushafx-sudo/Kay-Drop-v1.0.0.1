; Inno Setup script: per-user installer (no administrator rights needed).
; Build:  iscc /DMyAppVersion=1.1.0 installer\kaydrop.iss      (CI does this)
#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif

[Setup]
; Never change this GUID: it lets a newer installer replace the installed copy in place.
AppId={{B8E7A3D2-5C41-4F0A-9A3E-6B1D2C7E4F11}
AppName=KAY Drop
AppVersion={#MyAppVersion}
AppPublisher=KAY Drop Contributors
DefaultDirName={localappdata}\Programs\KAY Drop
DefaultGroupName=KAY Drop
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=KAY-Drop-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64
CloseApplications=yes
RestartApplications=no
UninstallDisplayIcon={app}\kay_drop.exe

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{autoprograms}\KAY Drop"; Filename: "{app}\kay_drop.exe"
Name: "{autodesktop}\KAY Drop"; Filename: "{app}\kay_drop.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Run]
; normal install: offer to start the app
Filename: "{app}\kay_drop.exe"; Description: "Start KAY Drop"; Flags: nowait postinstall skipifsilent
; silent update started by the app itself: start the new version again
Filename: "{app}\kay_drop.exe"; Flags: nowait; Check: WizardSilent

; User data (settings, history, paired devices) lives in %APPDATA%, outside {app}.
; It is intentionally NOT listed under [UninstallDelete], so updates and reinstalls keep it.
