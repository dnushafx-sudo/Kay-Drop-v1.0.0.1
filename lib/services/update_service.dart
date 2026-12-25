import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../platform/android_bridge.dart';
import '../version.dart';

class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size);
  final String name;
  final String url;
  final int size;
}

class ReleaseInfo {
  ReleaseInfo({
    required this.tag,
    required this.major,
    required this.minor,
    required this.patch,
    required this.build,
    required this.notes,
    required this.assets,
  });
  final String tag;
  final int major, minor, patch, build;
  final String notes;
  final List<ReleaseAsset> assets;
  String get label => 'v$major.$minor.$patch${build > 0 ? ' (build $build)' : ''}';
}

enum InstallResult { started, needsPermission, failed }

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Checks GitHub Releases for a newer version and installs it.
///
/// Privacy: nothing is contacted unless the user presses "Check for updates" (or switched on the
/// optional check at start). Every download is verified against the release's SHA256SUMS.txt
/// before it is installed; without a published checksum the update is refused.
///
/// Android: the APK must be signed with the SAME release keystore as the installed app, otherwise
/// Android refuses to install it over the old one ("package conflicts with an existing package").
/// Windows: installer builds are updated through the installer; portable builds through a helper
/// script that waits for this app to exit and then copies the new files over. User data lives in
/// the user's profile folder (not next to the program), so it is never touched.
class UpdateService {
  static final RegExp _ver = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:[+\-.]b?(\d+))?');

  static (int, int, int, int)? parseVersion(String tag) {
    final m = _ver.firstMatch(tag.trim());
    if (m == null) return null;
    return (int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!), int.tryParse(m.group(4) ?? '') ?? 0);
  }

  Future<ReleaseInfo?> fetchLatest() async {
    if (kGithubRepo.contains('OWNER')) {
      throw StateError('Updates are not configured in this build (the repository name was not set by the build).');
    }
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.getUrl(Uri.https('api.github.com', '/repos/$kGithubRepo/releases/latest'));
      req.headers
        ..set('Accept', 'application/vnd.github+json')
        ..set('X-GitHub-Api-Version', '2022-11-28')
        ..set('User-Agent', 'KAY-Drop/$kAppVersion');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode == 404) return null; // no release published yet
      if (res.statusCode != 200) throw HttpException('GitHub answered with ${res.statusCode}');
      final j = jsonDecode(body) as Map<String, dynamic>;
      final tag = j['tag_name'] as String;
      final v = parseVersion(tag);
      if (v == null) throw FormatException('Unrecognised release tag "$tag"');
      return ReleaseInfo(
        tag: tag,
        major: v.$1,
        minor: v.$2,
        patch: v.$3,
        build: v.$4,
        notes: (j['body'] as String?) ?? '',
        assets: [
          for (final a in (j['assets'] as List? ?? const []))
            ReleaseAsset(a['name'] as String, a['browser_download_url'] as String, (a['size'] as num?)?.toInt() ?? 0),
        ],
      );
    } finally {
      c.close(force: true);
    }
  }

  bool isNewer(ReleaseInfo r) {
    final cur = parseVersion('$kAppVersion+$kBuildNumber')!;
    final n = (r.major, r.minor, r.patch, r.build);
    if (n.$1 != cur.$1) return n.$1 > cur.$1;
    if (n.$2 != cur.$2) return n.$2 > cur.$2;
    if (n.$3 != cur.$3) return n.$3 > cur.$3;
    return n.$4 > cur.$4;
  }

  /// True when this copy was installed by the Inno Setup installer (it leaves unins000.exe behind).
  static bool get isWindowsInstallerBuild =>
      Platform.isWindows && File(p.join(p.dirname(Platform.resolvedExecutable), 'unins000.exe')).existsSync();

  Future<ReleaseAsset?> pickAsset(ReleaseInfo r) async {
    ReleaseAsset? find(bool Function(String) test) {
      for (final a in r.assets) {
        if (test(a.name)) return a;
      }
      return null;
    }

    if (Platform.isAndroid) {
      final abis = await AndroidBridge.supportedAbis();
      for (final abi in [...abis, 'arm64-v8a']) {
        final a = find((n) => n.endsWith('-$abi.apk'));
        if (a != null) return a;
      }
      return null;
    }
    if (Platform.isWindows) {
      if (isWindowsInstallerBuild) return find((n) => n.startsWith('KAY-Drop-Setup') && n.endsWith('.exe'));
      return find((n) => n.endsWith('-windows-portable.zip'));
    }
    return null;
  }

  Future<String> _updatesDir() async {
    final d = Directory(p.join((await getApplicationSupportDirectory()).path, 'updates'));
    await d.create(recursive: true);
    return d.path;
  }

  Future<String?> _expectedSha(ReleaseInfo r, String assetName) async {
    ReleaseAsset? sums;
    for (final a in r.assets) {
      if (a.name == 'SHA256SUMS.txt') sums = a;
    }
    if (sums == null) return null;
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.getUrl(Uri.parse(sums.url));
      req.headers.set('User-Agent', 'KAY-Drop/$kAppVersion');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final text = await res.transform(utf8.decoder).join();
      for (final line in const LineSplitter().convert(text)) {
        final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
        if (m != null && m.group(2)!.trim() == assetName) return m.group(1)!.toLowerCase();
      }
      return null;
    } finally {
      c.close(force: true);
    }
  }

  /// Streams the asset to disk while hashing it, then compares with the published checksum.
  Future<File> download(ReleaseInfo r, ReleaseAsset a, void Function(int received, int total) onProgress) async {
    final expected = await _expectedSha(r, a.name);
    if (expected == null) {
      throw StateError('This release does not publish a checksum for ${a.name}, so the download cannot be verified. Update refused.');
    }
    final dir = await _updatesDir();
    final finalFile = File(p.join(dir, a.name));
    final tmp = File('${finalFile.path}.download');
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await c.getUrl(Uri.parse(a.url));
      req.headers
        ..set('User-Agent', 'KAY-Drop/$kAppVersion')
        ..set('Accept', 'application/octet-stream');
      final res = await req.close();
      if (res.statusCode != 200) throw HttpException('Download failed (HTTP ${res.statusCode})');
      final total = res.contentLength > 0 ? res.contentLength : a.size;
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      var received = 0;
      final sink = tmp.openWrite();
      await sink.addStream(res.map((chunk) {
        hasher.add(chunk);
        received += chunk.length;
        onProgress(received, total);
        return chunk;
      }));
      await sink.flush();
      await sink.close();
      hasher.close();
      if (digest.value.toString() != expected) {
        await tmp.delete();
        throw StateError('Checksum mismatch: the download is damaged or was tampered with. Nothing was installed.');
      }
      if (finalFile.existsSync()) await finalFile.delete();
      await tmp.rename(finalFile.path);
      return finalFile;
    } finally {
      c.close(force: true);
    }
  }

  /// Android: opens the system installer. Windows: hands over to the installer / helper script;
  /// the caller must exit the app right after a successful return on Windows.
  Future<InstallResult> install(File f) async {
    if (Platform.isAndroid) {
      final r = await AndroidBridge.installApk(f.path);
      if (r == 'started') return InstallResult.started;
      if (r == 'needs_permission') return InstallResult.needsPermission;
      return InstallResult.failed;
    }
    if (Platform.isWindows) {
      final exe = Platform.resolvedExecutable;
      final appDir = p.dirname(exe);
      if (isWindowsInstallerBuild) {
        await Process.start(
          f.path,
          ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CLOSEAPPLICATIONS'],
          mode: ProcessStartMode.detached,
        );
      } else {
        if (!_canWrite(appDir)) {
          throw StateError('The program folder is not writable ($appDir). Move KAY Drop to a normal folder in your user profile, or use the installer version.');
        }
        final script = File(p.join(f.parent.path, 'kaydrop_update.ps1'));
        await script.writeAsString(_updaterScript, flush: true);
        await Process.start(
          'powershell.exe',
          ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path, '$pid', f.path, appDir, exe],
          mode: ProcessStartMode.detached,
        );
      }
      return InstallResult.started;
    }
    return InstallResult.failed;
  }

  bool _canWrite(String dir) {
    try {
      final t = File(p.join(dir, '.kaydrop_write_test'));
      t.writeAsStringSync('x');
      t.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Removes old downloads (they can be tens of MB).
  Future<void> cleanupDownloads() async {
    try {
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'updates'));
      if (!dir.existsSync()) return;
      final cutoff = DateTime.now().subtract(const Duration(days: 1));
      await for (final e in dir.list()) {
        if (e is File && e.statSync().modified.isBefore(cutoff)) await e.delete();
      }
    } catch (_) {}
  }

  /// Waits until the running app has exited (so its files are unlocked), copies the new files over
  /// the old ones (retrying locked files), then starts the app again, even if copying failed.
  static const String _updaterScript = r'''
param([int]$ProcId, [string]$Zip, [string]$Target, [string]$Exe)
$log = Join-Path $env:TEMP 'kaydrop_update.log'
$tmp = Join-Path $env:TEMP ('kaydrop_update_' + [guid]::NewGuid().ToString('N'))
try {
  Wait-Process -Id $ProcId -Timeout 90 -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 1
  Expand-Archive -LiteralPath $Zip -DestinationPath $tmp -Force
  $src = $tmp
  $kids = @(Get-ChildItem -LiteralPath $tmp)
  if ($kids.Count -eq 1 -and $kids[0].PSIsContainer) { $src = $kids[0].FullName }
  robocopy $src $Target /E /R:10 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }
} catch {
  Add-Content -Path $log -Value ((Get-Date).ToString('s') + ' ' + $_.Exception.Message)
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  Start-Process -FilePath $Exe
}
''';
}
