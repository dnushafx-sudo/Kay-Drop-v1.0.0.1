import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';

String fmtBytes(int b) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  double v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${u[i]}';
}

String fmtSpeed(double bytesPerSecond) => '${fmtBytes(bytesPerSecond.round())}/s';

String fmtDuration(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  if (h > 0) return '${h}h ${m.toString().padLeft(2, '0')}m';
  if (m > 0) return '${m}m ${s.toString().padLeft(2, '0')}s';
  return '${s}s';
}

/// Expands files and folders (recursively, no zipping) into a flat list of [FileMeta].
Future<List<FileMeta>> buildMetas(Iterable<String> paths, {int start = 0}) async {
  final out = <FileMeta>[];
  var n = start;

  Future<void> add(File f, String rel) async {
    out.add(FileMeta(
      id: '${n++}',
      fileName: p.basename(f.path),
      size: await f.length(),
      relativePath: rel.replaceAll('\\', '/'),
      localPath: f.path,
    ));
  }

  for (final path in paths) {
    try {
      final type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.file) {
        await add(File(path), p.basename(path));
      } else if (type == FileSystemEntityType.directory) {
        final root = p.basename(path);
        await for (final e in Directory(path).list(recursive: true, followLinks: false)) {
          if (e is File) await add(e, p.join(root, p.relative(e.path, from: path)));
        }
      }
    } catch (_) {
      // unreadable entry: skip it
    }
  }
  return out;
}

final _reserved = RegExp(r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$', caseSensitive: false);

/// One path segment made safe for Windows + Android file systems.
String safeSegment(String s) {
  var r = s.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_');
  r = r.replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\u2066-\u2069]'), '').trim(); // hidden direction tricks
  while (r.endsWith('.')) {
    r = r.substring(0, r.length - 1);
  }
  if (_reserved.hasMatch(r)) r = '_$r';
  return r;
}

/// Sanitises a path received from the network: strips drive letters, "..", "." and
/// empty segments so a sender can never write outside the save folder (path traversal).
String safeRelativePath(String rel, String fallbackName) {
  final parts = rel
      .split(RegExp(r'[\\/]'))
      .map(safeSegment)
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  if (parts.isEmpty) {
    final f = safeSegment(fallbackName);
    parts.add(f.isEmpty ? 'file' : f);
  }
  return p.joinAll(parts);
}

/// "name.ext" -> "name (1).ext" if the file already exists.
String uniquePath(String path) {
  if (!File(path).existsSync() && !Directory(path).existsSync()) return path;
  final dir = p.dirname(path);
  final base = p.basenameWithoutExtension(path);
  final ext = p.extension(path);
  for (var i = 1;; i++) {
    final c = p.join(dir, '$base ($i)$ext');
    if (!File(c).existsSync()) return c;
  }
}

/// True for addresses that only exist on local networks (RFC1918, link-local, loopback, CGNAT/VPN).
bool isPrivateIPv4(String ip) {
  final p = ip.split('.').map(int.tryParse).toList();
  if (p.length != 4 || p.any((e) => e == null)) return false;
  final a = p[0]!, b = p[1]!;
  return a == 10 ||
      a == 127 ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      (a == 169 && b == 254) ||
      (a == 100 && b >= 64 && b <= 127);
}

Future<List<String>> localIpv4s() async {
  final nics = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
  return [
    for (final n in nics)
      for (final a in n.addresses)
        if (!a.address.startsWith('169.254.')) a.address,
  ];
}
