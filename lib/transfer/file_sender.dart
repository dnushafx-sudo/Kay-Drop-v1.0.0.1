import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../models.dart';
import 'failures.dart';
import 'hashing.dart';

/// Permission to upload one file: session, token and what the receiver already holds.
class FileGrant {
  const FileGrant(this.sessionId, this.token, this.have, this.digests);
  final String sessionId;
  final String token;
  final int have; // verified blocks the receiver already has (resume point)
  final List<String> digests; // their SHA-256 digests
}

/// The receiver lost the session (app restarted, timeout ...). We re-handshake and resume.
class SessionLost implements Exception {
  const SessionLost();
}

/// Sends ONE file as a series of verified 8 MiB blocks.
///
///  * every block carries its SHA-256; the receiver rejects damaged blocks (we resend them)
///  * transient network errors are retried with exponential backoff, only the current block is lost
///  * after the last block the receiver re-reads the stored file, verifies the SHA-256 of the whole
///    file and only then renames it. We report success only after that verified acknowledgement.
class FileSender {
  FileSender({
    required this.http,
    required this.target,
    required this.item,
    required this.onBytes,
    required this.onResumed,
    required this.onChanged,
    required this.refresh,
  });

  final HttpClient http;
  final Device target;
  final TransferItem item;
  final void Function(int) onBytes; // + when sent, - when a block must be sent again
  final void Function(int) onResumed; // bytes that were already on the receiver
  final void Function() onChanged;
  final Future<FileGrant> Function(String staleSessionId) refresh; // asks for a fresh session; gets the id of the dead one

  static const _maxAttempts = 12;
  // Developer test hooks: KAYDROP_TEST=corrupt_block:N | corrupt_always:N | drop_block:N
  static final String _test = Platform.environment['KAYDROP_TEST'] ?? '';
  bool _testFired = false;
  int _counted = 0;

  Future<void> send(FileMeta f, FileGrant first) async {
    var grant = first;
    for (var round = 0; round < 4; round++) {
      try {
        await _attempt(f, grant);
        return;
      } on SessionLost {
        item.note = 'Receiver restarted. Resuming...';
        onChanged();
        grant = await refresh(grant.sessionId);
      }
    }
    throw TransferException(const TransferFailure(FailKind.connectionLost, 'The receiver kept losing the session'));
  }

  void _check() {
    if (item.cancelled) throw TransferException(const TransferFailure(FailKind.cancelled));
  }

  Uri _uri(String path, FileGrant g, [Map<String, String>? extra]) => Uri(
        scheme: 'https',
        host: target.ip,
        port: target.port,
        path: '$kApi/$path',
        queryParameters: {'sessionId': g.sessionId, 'fileId': _fileId, 'token': g.token, ...?extra},
      );

  late String _fileId;

  Future<void> _attempt(FileMeta f, FileGrant g) async {
    _fileId = f.id;
    final file = File(f.localPath!);
    final FileStat st;
    try {
      if (!await file.exists()) throw TransferException(TransferFailure(FailKind.fileMissing, f.fileName));
      st = await file.stat();
    } on FileSystemException catch (e) {
      throw TransferException(classifyFsError(e, f.fileName));
    }
    if (st.size != f.size) throw TransferException(TransferFailure(FailKind.sourceChanged, f.fileName));

    final blocks = blockCountFor(f.size);
    final RandomAccessFile raf;
    try {
      raf = await file.open();
    } on FileSystemException catch (e) {
      throw TransferException(classifyFsError(e, f.fileName));
    }

    try {
      final digests = <String>[];
      var start = min(g.have, blocks);

      // The receiver may already hold a verified prefix. Compare it with OUR file so a file that
      // was edited in the meantime is never stitched together from two versions.
      if (start > 0) {
        item.note = 'Checking the part that was already sent...';
        onChanged();
        for (var i = 0; i < start; i++) {
          _check();
          final b = await _read(raf, f.size, i);
          final d = await hashBlockIsolated(b);
          if (i >= g.digests.length || d != g.digests[i]) {
            start = i;
            break;
          }
          digests.add(d);
        }
        item.note = null;
      }
      final startBytes = start >= blocks ? f.size : start * kBlockSize;
      onResumed(startBytes - _counted);
      _counted = startBytes;
      onChanged();

      Future<Uint8List>? next = start < blocks ? _read(raf, f.size, start) : null;
      for (var i = start; i < blocks; i++) {
        await item.waitIfPaused();
        _check();
        final bytes = await next!;
        next = (i + 1 < blocks) ? _read(raf, f.size, i + 1) : null; // read ahead while this block uploads
        final digest = await hashBlockIsolated(bytes);
        await _putBlock(g, i, bytes, digest);
        digests.add(digest);
      }

      // The file must not have changed while we were sending it.
      final after = await file.stat();
      if (after.size != f.size || after.modified != st.modified) {
        throw TransferException(TransferFailure(FailKind.sourceChanged, f.fileName));
      }
      await _complete(f, g, fileDigestFromBlocks(digests));
    } on FileSystemException catch (e) {
      throw TransferException(classifyFsError(e, f.fileName));
    } finally {
      await raf.close();
    }
  }

  Future<Uint8List> _read(RandomAccessFile raf, int size, int index) async {
    await raf.setPosition(index * kBlockSize);
    final want = blockLengthFor(size, index);
    final b = await raf.read(want);
    if (b.length != want) throw TransferException(const TransferFailure(FailKind.sourceChanged, 'The file became shorter while sending'));
    return b;
  }

  Stream<List<int>> _slices(Uint8List b, void Function(int) counted) async* {
    const step = 256 * 1024;
    for (var o = 0; o < b.length; o += step) {
      final e = min(o + step, b.length);
      counted(e - o); // counted when the socket actually pulls it (back-pressure aware)
      yield Uint8List.sublistView(b, o, e);
    }
  }

  bool _corruptNow(int index) {
    if (_test.startsWith('corrupt_always:')) return int.tryParse(_test.split(':')[1]) == index;
    if (_test.startsWith('corrupt_block:') && !_testFired && int.tryParse(_test.split(':')[1]) == index) {
      _testFired = true;
      return true;
    }
    return false;
  }

  Future<void> _putBlock(FileGrant g, int index, Uint8List bytes, String digest) async {
    var checksumFails = 0;
    for (var attempt = 1;; attempt++) {
      await item.waitIfPaused();
      _check();
      var sent = 0;
      String? retryReason;
      HttpClientRequest? req;
      void retract() {
        if (sent != 0) {
          onBytes(-sent);
          _counted -= sent;
          sent = 0;
        }
      }

      try {
        var wire = bytes;
        if (_corruptNow(index)) {
          wire = Uint8List.fromList(bytes);
          wire[wire.length ~/ 2] ^= 0x01; // damaged in transit, the header digest is still the true one
        }
        if (_test.startsWith('drop_block:') && !_testFired && int.tryParse(_test.split(':')[1]) == index) {
          _testFired = true;
          throw const SocketException('Test hook: simulated connection drop');
        }
        final op = (() async {
          final r = await http.putUrl(_uri('block', g, {'index': '$index'}));
          req = r;
          r.headers.contentType = ContentType.binary;
          r.headers.set('x-block-sha256', digest);
          r.contentLength = wire.length;
          await r.addStream(_slices(wire, (n) {
            sent += n;
            _counted += n;
            onBytes(n);
          }));
          final res = await r.close();
          final body = await res.transform(utf8.decoder).join();
          return (res.statusCode, body);
        })();
        // if we give up on a stalled request, its late failure must not surface as an unhandled error
        op.catchError((Object _) => (0, ''));
        final result = await op.timeout(const Duration(minutes: 3));

        final code = result.$1;
        if (code == 200) return;
        retract();
        final err = _errCode(result.$2);
        if (code == 403) throw const SessionLost();
        if (code == 409) {
          if (err == 'cancelled') throw TransferException(const TransferFailure(FailKind.cancelled, 'Cancelled by the receiver'));
          throw const SessionLost();
        }
        if (code == 507) throw TransferException(const TransferFailure(FailKind.diskFull, 'The receiving device is out of space'));
        if (code == 400 || code == 413) throw TransferException(TransferFailure(FailKind.protocol, err));
        if (code == 422) {
          checksumFails++;
          if (checksumFails >= 3) {
            throw TransferException(TransferFailure(FailKind.checksum, 'Block ${index + 1} kept arriving damaged'));
          }
          retryReason = 'A block was damaged in transit';
        } else {
          retryReason = 'The receiver answered with error $code';
        }
      } on TimeoutException {
        req?.abort();
        retract();
        retryReason = 'The receiver stopped responding';
      } on HandshakeException {
        retract();
        throw TransferException(const TransferFailure(FailKind.security, "The other device's certificate changed"));
      } on SocketException catch (e) {
        retract();
        retryReason = classifyError(e).detail ?? 'Connection lost';
      } on HttpException catch (e) {
        retract();
        retryReason = e.message;
      }

      final reason = retryReason ?? 'Unknown error';
      if (attempt >= _maxAttempts) {
        throw TransferException(TransferFailure(FailKind.connectionLost, '$reason (gave up after $attempt tries)'));
      }
      await _backoff(attempt, reason);
    }
  }

  Future<void> _backoff(int attempt, String reason) async {
    final secs = min(30, 1 << min(attempt - 1, 5));
    for (var left = secs; left > 0; left--) {
      item.note = '$reason. Retrying in ${left}s (try $attempt of $_maxAttempts)...';
      onChanged();
      for (var i = 0; i < 4; i++) {
        _check();
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    item.note = null;
    onChanged();
  }

  Future<(int, String)> _call(String method, String path, FileGrant g, {Object? body, Duration timeout = const Duration(seconds: 30)}) {
    final op = (() async {
      final r = method == 'GET' ? await http.getUrl(_uri(path, g)) : await http.postUrl(_uri(path, g));
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        r.headers.contentType = ContentType.json;
        r.contentLength = bytes.length;
        r.add(bytes);
      }
      final res = await r.close();
      return (res.statusCode, await res.transform(utf8.decoder).join());
    })();
    op.catchError((Object _) => (0, ''));
    return op.timeout(timeout);
  }

  /// Asks the receiver to verify the stored file, then waits for its verified acknowledgement.
  Future<void> _complete(FileMeta f, FileGrant g, String fileDigest) async {
    for (var attempt = 1;; attempt++) {
      _check();
      String reason;
      try {
        final r = await _call('POST', 'complete', g, body: {'sha256': fileDigest});
        if (r.$1 == 200 || r.$1 == 202) break;
        if (r.$1 == 403) throw const SessionLost();
        if (r.$1 == 409) {
          final err = _errCode(r.$2);
          if (err == 'cancelled') throw TransferException(const TransferFailure(FailKind.cancelled, 'Cancelled by the receiver'));
          throw const SessionLost();
        }
        reason = 'The receiver answered with error ${r.$1}';
      } on TimeoutException {
        reason = 'The receiver stopped responding';
      } on SocketException catch (e) {
        reason = classifyError(e).detail ?? 'Connection lost';
      } on HttpException catch (e) {
        reason = e.message;
      }
      if (attempt >= _maxAttempts) throw TransferException(TransferFailure(FailKind.connectionLost, reason));
      await _backoff(attempt, reason);
    }

    item.note = 'The receiver is verifying ${f.fileName}...';
    onChanged();
    final deadline = DateTime.now().add(Duration(minutes: 5, seconds: f.size ~/ (10 << 20)));
    while (true) {
      _check();
      if (DateTime.now().isAfter(deadline)) {
        throw TransferException(const TransferFailure(FailKind.timeout, 'The receiver did not finish verifying the file'));
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      try {
        final r = await _call('GET', 'result', g);
        if (r.$1 == 403) throw const SessionLost();
        if (r.$1 != 200) continue;
        final j = jsonDecode(r.$2) as Map<String, dynamic>;
        final state = j['state'];
        if (state == 'ok') {
          if (j['sha256'] != fileDigest || (j['size'] as num?)?.toInt() != f.size) {
            throw TransferException(const TransferFailure(FailKind.checksum, 'The receiver confirmed a different file'));
          }
          item.note = null;
          onChanged();
          return; // the only place that counts as "file delivered and verified"
        }
        if (state == 'failed') {
          throw TransferException(TransferFailure(kindFromName(j['error'] as String?), j['detail'] as String?));
        }
      } on TimeoutException {
        continue;
      } on SocketException {
        continue;
      } on HttpException {
        continue;
      }
    }
  }

  String? _errCode(String body) {
    try {
      return (jsonDecode(body) as Map)['error'] as String?;
    } catch (_) {
      return null;
    }
  }
}
