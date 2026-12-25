import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models.dart';
import '../transfer/failures.dart';
import '../transfer/file_sender.dart';
import 'cert_service.dart';

class PrepareResult {
  PrepareResult(this.sessionId, this.cancelToken, this.grants);
  final String sessionId;
  final String cancelToken;
  final Map<String, FileGrant> grants; // fileId -> grant
}

/// Outgoing side: talks HTTPS to another device's [ServerService].
class ClientService {
  /// Self-signed certs are accepted ONLY if their SHA-256 fingerprint equals the one we expect
  /// for that device (certificate pinning). `expectedFp == null` is used for probing unknown
  /// hosts; the observed fingerprint is reported via [onFingerprint].
  HttpClient _client(String? expectedFp,
      {void Function(String)? onFingerprint, Duration timeout = const Duration(seconds: 6)}) {
    final c = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 15);
    c.badCertificateCallback = (cert, host, port) {
      final fp = fingerprintOf(cert.der);
      onFingerprint?.call(fp);
      return expectedFp == null || fp == expectedFp;
    };
    return c;
  }

  Uri _uri(Device d, String path, [Map<String, String>? q]) =>
      Uri(scheme: 'https', host: d.ip, port: d.port, path: '$kApi/$path', queryParameters: q);

  /// One pooled HTTPS client per send job: connections are kept alive and reused.
  HttpClient openClient(Device target) => _client(target.fingerprint);

  /// GET /info. Used by the subnet scan, "add by IP" and to verify favorites.
  Future<Device?> fetchInfo(String ip,
      {int port = kPort, Duration timeout = const Duration(milliseconds: 900)}) async {
    String? fp;
    final c = _client(null, onFingerprint: (f) => fp = f, timeout: timeout);
    try {
      final req = await c.getUrl(Uri(scheme: 'https', host: ip, port: port, path: '$kApi/info'));
      final res = await req.close().timeout(timeout * 3);
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200 || fp == null) return null;
      final j = jsonDecode(body) as Map<String, dynamic>;
      if (j['protocol'] != kProtocol) return null;
      final d = Device.fromJson(j, ip: ip);
      // Trust the fingerprint we actually observed on the wire, not the claimed one.
      return Device(
          alias: d.alias, deviceType: d.deviceType, fingerprint: fp!, port: d.port, ip: ip, platform: d.platform);
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }

  /// Step 1: offer files or text; the receiver may prompt its user (up to 60 s).
  /// For files the answer also says which blocks the receiver already holds (resume).
  Future<PrepareResult> prepare(Device target, Device me,
      {List<FileMeta> files = const [], String? text, String? pin}) async {
    final c = _client(target.fingerprint);
    try {
      final req = await c.postUrl(_uri(target, 'prepare-upload'));
      final bytes = utf8.encode(jsonEncode({
        'info': me.toJson(),
        if (text != null) 'text': text,
        'files': {for (final f in files) f.id: f.toJson()},
      }));
      req.headers.contentType = ContentType.json;
      if (pin != null) req.headers.set('x-kaydrop-pin', pin);
      req.contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(const Duration(seconds: 90));
      final body = await res.transform(utf8.decoder).join();
      switch (res.statusCode) {
        case 200:
          return _parsePrepare(body);
        case 401:
          final err = _err(body);
          throw TransferException(const TransferFailure(FailKind.pinWrong),
              pinRequired: err == 'pin_required', pinWrong: err == 'pin_invalid');
        case 403:
          throw TransferException(TransferFailure(FailKind.rejected, '${target.alias} declined the transfer'));
        case 429:
          final err = _err(body);
          throw TransferException(err == 'busy' || err == 'too_many_requests'
              ? const TransferFailure(FailKind.busy)
              : const TransferFailure(FailKind.tooManyAttempts));
        default:
          final j = _json(body);
          if (j != null && j['error'] is String) {
            throw TransferException(TransferFailure(kindFromName(j['error'] as String), j['detail'] as String?));
          }
          throw TransferException(TransferFailure(FailKind.protocol, 'Receiver answered with error ${res.statusCode}'));
      }
    } on TransferException {
      rethrow;
    } catch (e) {
      throw TransferException(classifyError(e));
    } finally {
      c.close(force: true);
    }
  }

  PrepareResult _parsePrepare(String body) {
    final j = jsonDecode(body) as Map<String, dynamic>;
    final sessionId = (j['sessionId'] as String?) ?? '';
    final grants = <String, FileGrant>{};
    ((j['files'] as Map?) ?? {}).forEach((k, v) {
      final m = (v as Map).cast<String, dynamic>();
      grants[k as String] = FileGrant(
        sessionId,
        m['token'] as String,
        (m['have'] as num?)?.toInt() ?? 0,
        ((m['digests'] as List?) ?? const []).cast<String>(),
      );
    });
    return PrepareResult(sessionId, (j['cancelToken'] as String?) ?? '', grants);
  }

  /// Tells the receiver we gave up on purpose (it then deletes the partial files).
  Future<void> cancelSession(Device target, PrepareResult prep) async {
    if (prep.sessionId.isEmpty) return;
    final c = _client(target.fingerprint, timeout: const Duration(seconds: 3));
    try {
      final req = await c.postUrl(_uri(target, 'cancel', {'sessionId': prep.sessionId, 'ct': prep.cancelToken}));
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
    } catch (_) {
      // best effort
    } finally {
      c.close(force: true);
    }
  }

  Map<String, dynamic>? _json(String body) {
    try {
      return (jsonDecode(body) as Map).cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  String? _err(String body) => _json(body)?['error'] as String?;
}
