/// Shared constants and data classes.
library;

import 'dart:async';

import 'transfer/failures.dart';

/// Used for BOTH the UDP discovery socket and the HTTPS server (different protocols, no clash).
const int kPort = 53317;

/// Same multicast group LocalSend uses (administratively scoped, link-local).
const String kMulticastGroup = '224.0.0.167';

/// Base path of the transfer API (v2 = block based, verified, resumable).
const String kApi = '/api/kaydrop/v2';

/// Protocol tag; peers with a different tag are ignored (old v1 apps are not visible).
const String kProtocol = 'kaydrop/2';

/// Removes control characters and invisible direction overrides (used to fake file
/// extensions or names, e.g. "photo<RLO>gpj.exe") and limits the length.
final RegExp _badChars = RegExp(r'[\u0000-\u001F\u007F\u200B-\u200F\u202A-\u202E\u2066-\u2069]');
String cleanText(String s, int maxLen) {
  final t = s.replaceAll(_badChars, '').trim();
  return t.length > maxLen ? t.substring(0, maxLen) : t;
}

/// A KAY Drop peer. `ip` is taken from the packet/connection source address,
/// which is more reliable than a self-reported address on multi-NIC machines.
class Device {
  Device({
    required this.alias,
    required this.deviceType,
    required this.fingerprint,
    this.port = kPort,
    this.ip = '',
    this.platform = '',
    this.viaScan = false,
    DateTime? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now();

  final String alias;
  final String deviceType; // 'desktop' | 'mobile'
  final String fingerprint; // SHA-256 of the TLS certificate (DER), hex
  final int port;
  final String platform; // 'android' | 'windows' | ...
  String ip;
  bool viaScan; // found by subnet scan (never expires automatically)
  DateTime lastSeen;

  bool get isMobile => deviceType == 'mobile';

  String get platformLabel {
    switch (platform) {
      case 'android':
        return 'Android';
      case 'windows':
        return 'Windows';
      case 'ios':
        return 'iOS';
      case 'linux':
        return 'Linux';
      case 'macos':
        return 'macOS';
    }
    return isMobile ? 'Mobile' : 'Desktop';
  }

  Map<String, dynamic> toJson() => {
        'alias': alias,
        'deviceType': deviceType,
        'fingerprint': fingerprint,
        'port': port,
        'platform': platform,
        'protocol': kProtocol,
      };

  factory Device.fromJson(Map<String, dynamic> j, {String ip = ''}) {
    final alias = cleanText(j['alias'] as String, 40);
    return Device(
      alias: alias.isEmpty ? 'Unknown' : alias,
      deviceType: (j['deviceType'] as String?) ?? 'desktop',
      fingerprint: j['fingerprint'] as String,
      port: (j['port'] as num?)?.toInt() ?? kPort,
      platform: (j['platform'] as String?) ?? '',
      ip: ip,
    );
  }
}

/// One file in a transfer. `relativePath` keeps folder structure ("Photos/2024/a.jpg").
class FileMeta {
  FileMeta({
    required this.id,
    required this.fileName,
    required this.size,
    required this.relativePath,
    this.localPath,
  });

  final String id;
  final String fileName;
  final int size;
  final String relativePath;
  final String? localPath; // sender side only

  Map<String, dynamic> toJson() => {'fileName': fileName, 'size': size, 'relativePath': relativePath};
}

/// What is needed to send a file again later (stored in history).
class RetryFile {
  const RetryFile(this.path, this.relativePath, this.size);
  final String path;
  final String relativePath;
  final int size;

  Map<String, dynamic> toJson() => {'path': path, 'rel': relativePath, 'size': size};
  factory RetryFile.fromJson(Map<String, dynamic> j) =>
      RetryFile(j['path'] as String, j['rel'] as String, (j['size'] as num).toInt());
}

enum TransferStatus { queued, waiting, active, paused, verifying, done, failed, cancelled }

/// A transfer row shown in the UI (one per send/receive session).
class TransferItem {
  TransferItem({
    required this.id,
    required this.title,
    required this.peer,
    required this.incoming,
    required this.total,
    this.isText = false,
    this.peerFingerprint,
    this.retryFiles = const [],
  });

  final String id;
  final String title;
  final String peer;
  final bool incoming;
  final int total;
  final bool isText;
  final String? peerFingerprint;
  final List<RetryFile> retryFiles;

  int done = 0;
  TransferStatus status = TransferStatus.queued;
  TransferFailure? failure;
  String? note; // e.g. "Connection lost. Retrying in 4s (try 3 of 12)..."
  bool cancelled = false;
  bool paused = false;
  void Function()? onCancel;

  final DateTime createdAt = DateTime.now();
  DateTime startedAt = DateTime.now();
  DateTime? finishedAt;

  // ---- speed: moving average over the last ~8 seconds (not a jumpy instant value)
  double speed = 0; // bytes per second
  double peakSpeed = 0;
  int _baseline = 0; // bytes that were already there when this run started (resume)
  final List<(int, int)> _samples = []; // (epoch ms, done)
  final List<Completer<void>> _waiters = [];

  bool get isLive =>
      status == TransferStatus.waiting ||
      status == TransferStatus.active ||
      status == TransferStatus.paused ||
      status == TransferStatus.verifying;

  bool get isFinished =>
      status == TransferStatus.done || status == TransferStatus.failed || status == TransferStatus.cancelled;

  double? get progress => total == 0 ? (status == TransferStatus.done ? 1 : null) : (done / total).clamp(0.0, 1.0);

  /// Remaining time based on the smoothed speed.
  Duration? get eta {
    if (speed < 2048 || total <= done) return null;
    final s = ((total - done) / speed).round();
    return Duration(seconds: s > 99 * 3600 ? 99 * 3600 : s);
  }

  double get avgSpeed {
    final end = finishedAt ?? DateTime.now();
    final ms = end.difference(startedAt).inMilliseconds;
    return ms <= 0 ? 0 : (done - _baseline) * 1000 / ms;
  }

  /// Called when bytes start to flow (after the receiver accepted).
  void markStarted() {
    status = TransferStatus.active;
    startedAt = DateTime.now();
    _baseline = done;
    _samples.clear();
    speed = 0;
  }

  /// Adds (or, for a retried block, removes) transferred bytes and refreshes the speed.
  void addBytes(int n) {
    done += n;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_samples.isEmpty || now - _samples.last.$1 >= 250) {
      _samples.add((now, done));
      while (_samples.length > 2 && now - _samples.first.$1 > 8000) {
        _samples.removeAt(0);
      }
      if (_samples.length >= 2) {
        final dt = (_samples.last.$1 - _samples.first.$1) / 1000.0;
        if (dt >= 1.0) {
          final v = (_samples.last.$2 - _samples.first.$2) / dt;
          speed = v < 0 ? 0 : v;
          if (speed > peakSpeed) peakSpeed = speed;
        }
      }
    }
  }

  /// Bytes that count as done without having been transferred in this run (resume).
  void adjust(int delta) {
    done += delta;
    _baseline += delta;
    _samples.clear();
  }

  // ---- pause / resume / cancel
  void pause() {
    if (!isLive || isFinishedOrQueued) return;
    paused = true;
    status = TransferStatus.paused;
    speed = 0;
  }

  bool get isFinishedOrQueued => isFinished || status == TransferStatus.queued;

  void resume() {
    paused = false;
    if (status == TransferStatus.paused) status = TransferStatus.active;
    _samples.clear();
    for (final w in _waiters) {
      if (!w.isCompleted) w.complete();
    }
    _waiters.clear();
  }

  /// Workers call this between blocks; it returns once the transfer is resumed or cancelled.
  Future<void> waitIfPaused() async {
    while (paused && !cancelled) {
      final c = Completer<void>();
      _waiters.add(c);
      await c.future;
    }
  }

  void cancel() {
    cancelled = true;
    resume(); // wake up paused workers so they can stop
    onCancel?.call();
  }
}

/// A finished transfer kept in the history list.
class HistoryEntry {
  HistoryEntry({
    required this.id,
    required this.title,
    required this.peer,
    required this.incoming,
    required this.bytes,
    required this.doneBytes,
    required this.time,
    required this.status,
    this.speed = 0,
    this.peak = 0,
    this.failure,
    this.peerFingerprint,
    this.files = const [],
  });

  final String id;
  final String title;
  final String peer;
  final bool incoming;
  final int bytes; // total size
  final int doneBytes; // how much arrived (matters for failed transfers)
  final DateTime time;
  final String status; // 'done' | 'failed' | 'cancelled'
  final double speed; // average
  final double peak; // top speed
  final TransferFailure? failure;
  final String? peerFingerprint;
  final List<RetryFile> files; // outgoing only: lets "Retry" send the same files again

  bool get ok => status == 'done';
  bool get canRetry => !incoming && !ok && files.isNotEmpty && peerFingerprint != null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'peer': peer,
        'incoming': incoming,
        'bytes': bytes,
        'done': doneBytes,
        'time': time.millisecondsSinceEpoch,
        'status': status,
        'speed': speed,
        'peak': peak,
        if (failure != null) 'failure': failure!.toJson(),
        if (peerFingerprint != null) 'peerFp': peerFingerprint,
        if (files.isNotEmpty) 'files': files.map((f) => f.toJson()).toList(),
      };

  /// Reads both the current format and the schema-1 format (which only had `ok`).
  factory HistoryEntry.fromJson(Map<String, dynamic> j) {
    final time = (j['time'] as num).toInt();
    final legacyOk = j['ok'] as bool?;
    return HistoryEntry(
      id: (j['id'] as String?) ?? 'h$time',
      title: j['title'] as String,
      peer: j['peer'] as String,
      incoming: j['incoming'] as bool,
      bytes: (j['bytes'] as num).toInt(),
      doneBytes: (j['done'] as num?)?.toInt() ?? (j['bytes'] as num).toInt(),
      time: DateTime.fromMillisecondsSinceEpoch(time),
      status: (j['status'] as String?) ?? ((legacyOk ?? true) ? 'done' : 'failed'),
      speed: (j['speed'] as num?)?.toDouble() ?? 0,
      peak: (j['peak'] as num?)?.toDouble() ?? 0,
      failure: j['failure'] == null ? null : TransferFailure.fromJson((j['failure'] as Map).cast<String, dynamic>()),
      peerFingerprint: j['peerFp'] as String?,
      files: ((j['files'] as List?) ?? const [])
          .map((e) => RetryFile.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
    );
  }
}

/// Incoming offer waiting for the user's decision.
class IncomingRequest {
  IncomingRequest({required this.sender, required this.files, this.text});
  final Device sender;
  final List<FileMeta> files;
  final String? text;
  int get totalBytes => files.fold(0, (a, f) => a + f.size);
}

class ReceivedText {
  ReceivedText(this.from, this.text, this.time);
  final String from;
  final String text;
  final DateTime time;
}
