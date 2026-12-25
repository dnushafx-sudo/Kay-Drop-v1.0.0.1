import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../transfer/failures.dart';
import '../transfer/hashing.dart';
import '../transfer/part_store.dart';
import '../util.dart';
import '../version.dart';

class _Slot {
  _Slot(this.meta, this.token);
  final FileMeta meta;
  final String token;
  late PartFile part;
  String state = 'new'; // new | verifying | ok | failed
  TransferFailure? failure;
  String? sha;
  bool busy = false;
}

class _Session {
  _Session(this.id, this.ip, this.item, this.slots, this.cancelToken) : remaining = slots.length;
  final String id;
  final String ip;
  final TransferItem item;
  final Map<String, _Slot> slots;
  final String cancelToken;
  int remaining;
  bool cancelled = false;
  DateTime last = DateTime.now();
  DateTime? finishedAt;
  bool get verifying => slots.values.any((s) => s.state == 'verifying');
}

/// HTTPS server (shelf) that receives files/text. Protocol v2:
///
///   GET  /info            device metadata
///   POST /prepare-upload  offer (PIN check + user approval); answer lists what is already stored (resume)
///   PUT  /block           one 8 MiB block, verified against its SHA-256 before it is written
///   POST /complete        sender's whole-file digest; the receiver verifies the stored file, then renames it
///   GET  /result          verification outcome (the sender only reports "done" after "ok")
///   POST /cancel          sender gave up on purpose
class ServerService {
  ServerService(this.app);
  final AppState app;

  HttpServer? _server;
  Timer? _gc;
  final Map<String, _Session> _sessions = {};
  final Map<String, (int, DateTime)> _fails = {}; // PIN brute-force protection per IP
  final Map<String, List<DateTime>> _hits = {}; // offers per minute per IP
  int _pending = 0; // approval dialogs currently open

  Future<void> start() async {
    final router = Router()
      ..get('$kApi/info', (Request r) => _json(200, {...app.me.toJson(), 'version': kAppVersion}))
      ..post('$kApi/prepare-upload', _prepare)
      ..put('$kApi/block', _block)
      ..post('$kApi/complete', _complete)
      ..get('$kApi/result', _result)
      ..post('$kApi/cancel', _cancel);

    // Only answer devices on a local network; anything coming from a public IP is refused.
    final handler = const Pipeline().addMiddleware(_localOnly).addHandler(router.call);
    _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, kPort, securityContext: app.cert.context);
    _server!.autoCompress = false;

    _gc = Timer.periodic(const Duration(seconds: 30), (_) => _sweep());
  }

  Future<void> stop() async {
    _gc?.cancel();
    await _server?.close(force: true);
    _server = null;
    _sessions.clear();
  }

  void _sweep() {
    final now = DateTime.now();
    for (final s in _sessions.values.toList()) {
      if (s.finishedAt != null) {
        if (now.difference(s.finishedAt!) > const Duration(minutes: 30)) _sessions.remove(s.id);
      } else if (!s.verifying && now.difference(s.last) > const Duration(minutes: 5)) {
        // Partial data stays on disk: the sender can resume later.
        _sessions.remove(s.id);
        app.finish(s.item,
            failure: const TransferFailure(FailKind.incomplete, 'The sender stopped responding. Partial data was kept so it can resume.'));
      }
    }
    _hits.removeWhere((_, l) => l.every((t) => now.difference(t) > const Duration(minutes: 1)));
  }

  // ------------------------------------------------------------ prepare
  Future<Response> _prepare(Request req) async {
    final ip = _ip(req);
    if (_blocked(ip)) return _json(429, {'error': 'too_many_attempts'});
    if (_rateLimited(ip)) return _json(429, {'error': 'too_many_requests'});

    // 1) PIN check comes first, before anything is shown to the user.
    if (app.settings.hasPin) {
      final pin = req.headers['x-kaydrop-pin'];
      if (pin == null || pin.isEmpty) return _json(401, {'error': 'pin_required'});
      if (!app.settings.verifyPin(pin)) {
        _fail(ip);
        return _json(401, {'error': 'pin_invalid'});
      }
      _fails.remove(ip);
    }

    // 2) Parse + validate.
    late final Device sender;
    String? text;
    final metas = <FileMeta>[];
    try {
      final rawBody = await _readLimited(req, 5 << 20); // never buffer more than 5 MB
      if (rawBody == null) return _json(413, {'error': 'request_too_large'});
      final body = jsonDecode(rawBody) as Map<String, dynamic>;
      sender = Device.fromJson((body['info'] as Map).cast<String, dynamic>(), ip: ip);
      text = body['text'] as String?;
      final raw = ((body['files'] as Map?) ?? {}).cast<String, dynamic>();
      if (raw.length > 100000) return _json(413, {'error': 'too_many_files'});
      for (final e in raw.entries) {
        final m = (e.value as Map).cast<String, dynamic>();
        final size = (m['size'] as num).toInt();
        if (size < 0) throw const FormatException('size');
        final name = cleanText(m['fileName'] as String, 255);
        final rel = cleanText((m['relativePath'] as String?) ?? name, 1024);
        metas.add(FileMeta(id: cleanText(e.key, 32), fileName: name, size: size, relativePath: rel.isEmpty ? name : rel));
      }
      if (text != null && text.length > 1000000) return _json(413, {'error': 'text_too_large'});
      if (metas.isEmpty && text == null) throw const FormatException('empty');
    } catch (_) {
      return _json(400, {'error': 'bad_request'});
    }

    // 3) Quick Save (verified favorite) or ask the user.
    final request = IncomingRequest(sender: sender, files: metas, text: text);
    var accepted = await app.isTrusted(sender);
    if (!accepted) {
      if (_pending >= 2) return _json(429, {'error': 'busy'}); // no popup flooding
      _pending++;
      try {
        accepted = await app.askIncoming(request);
      } finally {
        _pending--;
      }
    }
    if (!accepted) return _json(403, {'error': 'rejected'});

    // 4a) Text / URL: delivered right here.
    if (text != null) {
      app.receiveText(sender, text);
      return _json(200, {'sessionId': '', 'files': <String, dynamic>{}});
    }

    // 4b) Files: reserve (or resume) one .kdpart file per file.
    final item = app.startTransfer(
      title: metas.length == 1 ? metas.first.fileName : '${metas.length} files',
      peer: sender.alias,
      incoming: true,
      total: request.totalBytes,
      peerFingerprint: sender.fingerprint,
    );
    final dir = await app.saveDir();
    final slots = <String, _Slot>{};
    try {
      for (final m in metas) {
        final rel = safeRelativePath(m.relativePath, m.fileName);
        if (!p.isWithin(dir, p.join(dir, rel))) {
          throw TransferException(const TransferFailure(FailKind.protocol, 'Invalid file path'));
        }
        final slot = _Slot(m, _rand(16));
        slot.part = await PartStore.openOrCreate(senderFp: sender.fingerprint, saveDir: dir, meta: m, relPath: rel);
        slots[m.id] = slot;
      }
    } catch (e) {
      final f = classifyError(e);
      for (final s in slots.values) {
        if (s.part.have == 0) await s.part.discard(); // free names we reserved a moment ago
      }
      app.finish(item, failure: f);
      return _json(f.kind == FailKind.diskFull ? 507 : 500, {'error': f.kind.name, 'detail': f.detail});
    }

    item.done = slots.values.fold(0, (a, s) => a + s.part.verifiedBytes); // resumed bytes count as done
    item.markStarted();
    final id = _rand(16);
    final session = _Session(id, ip, item, slots, _rand(16));
    _sessions[id] = session;
    item.onCancel = () {
      session.cancelled = true;
      _sessions.remove(id);
      for (final s in slots.values) {
        s.part.discard();
      }
      app.finish(item, failure: const TransferFailure(FailKind.cancelled, 'Cancelled on this device'));
    };
    app.touch();
    return _json(200, {
      'sessionId': id,
      'cancelToken': session.cancelToken,
      'files': {
        for (final e in slots.entries)
          e.key: {'token': e.value.token, 'have': e.value.part.have, 'digests': e.value.part.digests},
      },
    });
  }

  // ------------------------------------------------------------ helpers shared by block/complete/result
  ({_Session s, _Slot slot})? _lookup(Request req) {
    final q = req.url.queryParameters;
    final s = _sessions[q['sessionId']];
    final slot = s?.slots[q['fileId']];
    if (s == null || slot == null || s.ip != _ip(req) || slot.token != q['token']) return null;
    s.last = DateTime.now();
    return (s: s, slot: slot);
  }

  // ------------------------------------------------------------ block
  Future<Response> _block(Request req) async {
    final found = _lookup(req);
    if (found == null) return _json(403, {'error': 'invalid_session'});
    final s = found.s;
    final slot = found.slot;
    if (s.cancelled) return _json(409, {'error': 'cancelled'});
    if (slot.state != 'new') return _json(409, {'error': 'state'});
    if (slot.busy) return _json(503, {'error': 'busy'}); // the sender retries a moment later
    final idx = int.tryParse(req.url.queryParameters['index'] ?? '');
    final part = slot.part;
    if (idx == null || idx < 0 || idx >= part.blockCount) return _json(400, {'error': 'bad_index'});
    if (idx > part.have) return _json(409, {'error': 'out_of_order', 'have': part.have});

    slot.busy = true;
    try {
      final expectLen = part.blockLength(idx);
      final declared = req.contentLength;
      if (declared != null && declared != expectLen) return _json(400, {'error': 'bad_block_length'});
      final digestHeader = req.headers['x-block-sha256']?.toLowerCase();
      if (digestHeader == null || digestHeader.length != 64) return _json(400, {'error': 'missing_digest'});

      // Bounded buffer: one block (<= 8 MiB) in memory, never the whole file.
      final bb = BytesBuilder();
      try {
        await for (final chunk in req.read().timeout(const Duration(seconds: 60))) {
          bb.add(chunk);
          if (bb.length > expectLen) return _json(413, {'error': 'block_too_large'});
        }
      } on TimeoutException {
        return _json(408, {'error': 'timeout'});
      }
      if (bb.length != expectLen) return _json(400, {'error': 'short_block'});
      final bytes = bb.takeBytes();

      final actual = await hashBlockIsolated(bytes);
      if (actual != digestHeader) return _json(422, {'error': 'checksum_mismatch'}); // sender resends this block

      if (idx < part.have) {
        // the sender re-sends an earlier block: take back the bytes we had counted for the old copy
        var removed = 0;
        for (var i = idx; i < part.have; i++) {
          removed += part.blockLength(i);
        }
        await part.truncateLedger(idx);
        app.progress(s.item, -removed);
      }
      await part.commitBlock(idx, bytes, actual); // written + fsync'ed + ledger updated
      app.progress(s.item, expectLen);
      return _json(200, {'have': part.have});
    } on FileSystemException catch (e) {
      final f = classifyFsError(e);
      if (f.kind == FailKind.diskFull) return _json(507, {'error': 'diskFull', 'detail': f.detail});
      return _json(500, {'error': f.kind.name, 'detail': f.detail});
    } catch (_) {
      return _json(500, {'error': 'io_error'});
    } finally {
      slot.busy = false;
    }
  }

  // ------------------------------------------------------------ complete / result
  Future<Response> _complete(Request req) async {
    final found = _lookup(req);
    if (found == null) return _json(403, {'error': 'invalid_session'});
    final s = found.s;
    final slot = found.slot;
    if (s.cancelled) return _json(409, {'error': 'cancelled'});
    if (slot.state == 'verifying' || slot.state == 'ok') return _json(202, {'state': slot.state});
    if (slot.state == 'failed') return _json(200, {'state': 'failed'});
    if (slot.part.have != slot.part.blockCount) {
      return _json(409, {'error': 'incomplete', 'have': slot.part.have});
    }
    String expected;
    try {
      final body = jsonDecode(await _readLimited(req, 4096) ?? '') as Map<String, dynamic>;
      expected = (body['sha256'] as String).toLowerCase();
    } catch (_) {
      return _json(400, {'error': 'bad_request'});
    }
    slot.state = 'verifying';
    s.item.status = TransferStatus.verifying;
    app.touch();
    unawaited(_verify(s, slot, expected)); // runs in the background; the sender polls /result
    return _json(202, {'state': 'verifying'});
  }

  Future<void> _verify(_Session s, _Slot slot, String expected) async {
    try {
      await slot.part.verifyAndFinalize(expected);
      slot.state = 'ok';
      slot.sha = expected;
      s.last = DateTime.now();
      if (--s.remaining == 0) {
        s.finishedAt = DateTime.now();
        app.finish(s.item); // only now: the file is verified AND renamed
      } else {
        s.item.status = TransferStatus.active;
        app.touch();
      }
    } catch (e) {
      slot.state = 'failed';
      slot.failure = classifyError(e);
      s.finishedAt = DateTime.now();
      app.finish(s.item, failure: slot.failure);
    }
  }

  Response _result(Request req) {
    final found = _lookup(req);
    if (found == null) return _json(403, {'error': 'invalid_session'});
    final slot = found.slot;
    switch (slot.state) {
      case 'ok':
        return _json(200, {'state': 'ok', 'sha256': slot.sha, 'size': slot.meta.size});
      case 'failed':
        return _json(200, {'state': 'failed', 'error': slot.failure?.kind.name, 'detail': slot.failure?.detail});
      default:
        return _json(200, {'state': slot.state});
    }
  }

  Response _cancel(Request req) {
    final q = req.url.queryParameters;
    final s = _sessions[q['sessionId']];
    if (s == null || s.ip != _ip(req) || s.cancelToken != q['ct']) return _json(403, {'error': 'invalid_session'});
    s.cancelled = true;
    _sessions.remove(s.id);
    for (final slot in s.slots.values) {
      if (slot.state != 'ok') slot.part.discard(); // the sender abandoned it on purpose
    }
    app.finish(s.item, failure: const TransferFailure(FailKind.cancelled, 'Cancelled by the sender'));
    return _json(200, {});
  }

  // ------------------------------------------------------------ helpers
  String _ip(Request r) =>
      (r.context['shelf.io.connection_info'] as HttpConnectionInfo?)?.remoteAddress.address ?? '';

  Response _json(int code, Object body) =>
      Response(code, body: jsonEncode(body), headers: {'content-type': 'application/json'});

  /// After 5 wrong PINs from one address the lock-out grows: 1, 2, 4 ... 60 minutes.
  bool _blocked(String ip) {
    final f = _fails[ip];
    return f != null && f.$1 >= 5 && DateTime.now().isBefore(f.$2);
  }

  void _fail(String ip) {
    final n = (_fails[ip]?.$1 ?? 0) + 1;
    final lock = n >= 5 ? Duration(minutes: min(60, 1 << ((n ~/ 5) - 1))) : Duration.zero;
    _fails[ip] = (n, DateTime.now().add(lock));
  }

  /// Max 12 offers per minute per address.
  bool _rateLimited(String ip) {
    final now = DateTime.now();
    final l = _hits.putIfAbsent(ip, () => []);
    l.removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    l.add(now);
    return l.length > 12;
  }

  Handler _localOnly(Handler inner) => (Request req) {
        if (!isPrivateIPv4(_ip(req))) return Response.forbidden('local network only');
        return inner(req);
      };

  Future<String?> _readLimited(Request req, int max) async {
    final len = req.contentLength;
    if (len != null && len > max) return null;
    final bytes = <int>[];
    await for (final c in req.read()) {
      bytes.addAll(c);
      if (bytes.length > max) return null;
    }
    return utf8.decode(bytes);
  }

  String _rand(int bytes) {
    final r = Random.secure();
    return List.generate(bytes, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}
