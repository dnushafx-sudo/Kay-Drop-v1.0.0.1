# Run once from the project root (PowerShell):  .\scripts\setup.ps1
# Generates the android/ and windows/ runner folders and applies KAY Drop's platform config.
$ErrorActionPreference = 'Stop'

flutter create --platforms=windows,android --org com.kay --project-name kay_drop .

# Android: permissions + multicast lock
Copy-Item platform\android\AndroidManifest.xml android\app\src\main\AndroidManifest.xml -Force
$kt = 'android\app\src\main\kotlin\com\kay\kay_drop'
New-Item -ItemType Directory -Force $kt | Out-Null
Copy-Item platform\android\MainActivity.kt "$kt\MainActivity.kt" -Force

# Windows: nicer window title
(Get-Content windows\runner\main.cpp) -replace 'L"kay_drop"', 'L"KAY Drop"' | Set-Content windows\runner\main.cpp

# The default counter-app test no longer matches our app
Remove-Item test\widget_test.dart -ErrorAction SilentlyContinue

flutter pub get
Write-Host "`nSetup complete. Run:  flutter run -d windows" -ForegroundColor Green
