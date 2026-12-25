import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models.dart';
import '../util.dart';
import 'failures.dart';
import 'hashing.dart';

Future<void> _quietDelete(String path) async {
  try {
    final f = File(path);
    if (f.existsSync()) await f.delete();
  } catch (_) {}
}

/// A file that is being received. Data goes to `<name>.kdpart` and is only renamed to
/// `<name>` after every block and the whole file passed SHA-256 verification.
///
/// A small ledger (`resume/<key>.idx`, one line per verified block) survives crashes and
/// restarts. That is what makes resuming possible.
class PartFile {
  PartFile({
    required this.finalPath,
    required this.partPath,
    required this.idxPath,
    required this.metaPath,
    required this.size,
    required this.digests,
  });

  final String finalPath;
  final String partPath;
  final String idxPath;
  final String metaPath;
  final int size;
  final List<String> digests; // verified blocks 0 .. have-1

  int get have => digests.length;
  int get blockCount => blockCountFor(size);
  int blockLength(int i) => blockLengthFor(size, i);
  int get verifiedBytes => have >= blockCount ? size : have * kBlockSize;

  /// Forget ledger entries from [keep] on (used when the sender re-sends an earlier block).
  Future<void> truncateLedger(int keep) async {
    if (keep >= digests.length) return;
    digests.removeRange(keep, digests.length);
    await _rewriteLedger();
  }

  Future<void> _rewriteLedger() async {
    final sb = StringBuffer();
    for (var i = 0; i < digests.length; i++) {
      sb.writeln('$i ${digests[i]}');
    }
    await File(idxPath).writeAsString(sb.toString(), flush: true);
  }

  /// Writes one verified block and records it. Blocks are always written at the end of the
  /// verified data, so the file is only ever appended to (this also works with O_APPEND on Android).
  Future<void> commitBlock(int index, Uint8List bytes, String digest) async {
    if (index < digests.length) await truncateLedger(index);
    final offset = index * kBlockSize;
    final raf = await File(partPath).open(mode: FileMode.append);
    try {
      await raf.truncate(offset); // drops any half-written, unverified tail
      await raf.setPosition(offset);
      await raf.writeFrom(bytes);
      await raf.flush(); // fsync: the block is on disk before the ledger says so
    } finally {
      await raf.close();
    }
    await File(idxPath).writeAsString('$index $digest\n', mode: FileMode.append, flush: true);
    digests.add(digest);
  }

  /// Checks length + SHA-256 of the data really stored on disk, flushes it and atomically
  /// renames it to its final name. Returns the final path. Throws if anything is off.
  Future<String> verifyAndFinalize(String expectedDigest) async {
    if (have != blockCount) {
      throw TransferException(TransferFailure(FailKind.incomplete, 'Only $have of $blockCount blocks were received'));
    }
    final f = File(partPath);
    final len = await f.length();
    if (len != size) {
      await discard();
      throw TransferException(TransferFailure(FailKind.checksum, 'Stored $len bytes but expected $size'));
    }

    // Developer test hook (KAYDROP_TEST=tamper_part): damages the stored data to prove that the
    // verification step catches corruption on disk.
    if ((Platform.environment['KAYDROP_TEST'] ?? '') == 'tamper_part' && size > 0) {
      final t = await f.open(mode: FileMode.append);
      try {
        await t.writeFrom([0xFF]);
        await t.flush();
      } finally {
        await t.close();
      }
    }

    final path = partPath;
    // Second, independent pass over the bytes that are really stored (in a worker isolate).
    final onDisk = await Isolate.run(() => computeFileDigest(path));
    final fromLedger = fileDigestFromBlocks(digests);
    if (onDisk != expectedDigest || fromLedger != expectedDigest) {
      await discard();
      throw TransferException(TransferFailure(
        FailKind.checksum,
        onDisk != fromLedger
            ? 'The file stored on disk differs from what was received'
            : 'Sender and receiver computed different checksums',
      ));
    }

    final raf = await f.open(mode: FileMode.append);
    try {
      await raf.flush();
    } finally {
      await raf.close();
    }
    var target = finalPath;
    if (File(target).existsSync()) target = uniquePath(target);
    await f.rename(target); // atomic on one volume: the final name never points at partial data
    await _quietDelete(idxPath);
    await _quietDelete(metaPath);
    return target;
  }

  /// Deletes the partial file and its ledger.
  Future<void> discard() async {
    await _quietDelete(partPath);
    await _quietDelete(idxPath);
    await _quietDelete(metaPath);
  }
}

class PartStore {
  static late String _dir;

  static Future<void> init(String supportDir) async {
    _dir = p.join(supportDir, 'resume');
    await Directory(_dir).create(recursive: true);
  }

  static String _key(String senderFp, String rel, int size) =>
      sha256.convert(utf8.encode('$senderFp|$rel|$size')).toString().substring(0, 24);

  /// Finds a resumable partial file for (sender, path, size) or reserves a new one.
  static Future<PartFile> openOrCreate({
    required String senderFp,
    required String saveDir,
    required FileMeta meta,
    required String relPath,
  }) async {
    final key = _key(senderFp, relPath, meta.size);
    final metaPath = p.join(_dir, '$key.json');
    final idxPath = p.join(_dir, '$key.idx');

    final mf = File(metaPath);
    if (mf.existsSync()) {
      try {
        final m = jsonDecode(await mf.readAsString()) as Map<String, dynamic>;
        final partPath = m['partPath'] as String;
        if (m['size'] == meta.size && m['blockSize'] == kBlockSize && File(partPath).existsSync()) {
          final ledger = await _readLedger(File(idxPath));
          final partLen = await File(partPath).length();
          // a block only counts if all of its bytes are really present in the .kdpart file
          var valid = 0;
          while (valid < ledger.length) {
            final end = (valid + 1) * kBlockSize;
            final blockEnd = end > meta.size ? meta.size : end;
            if (blockEnd > partLen) break;
            valid++;
          }
          final part = PartFile(
            finalPath: m['finalPath'] as String,
            partPath: partPath,
            idxPath: idxPath,
            metaPath: metaPath,
            size: meta.size,
            digests: ledger.sublist(0, valid),
          );
          if (valid < ledger.length) await part._rewriteLedger();
          return part;
        }
      } catch (_) {/* unreadable resume info: start fresh below */}
      await _quietDelete(metaPath);
      await _quietDelete(idxPath);
    }

    final desired = p.join(saveDir, relPath);
    await Directory(p.dirname(desired)).create(recursive: true);
    final finalPath = await _reserve(desired);
    final part = PartFile(
      finalPath: finalPath,
      partPath: '$finalPath.kdpart',
      idxPath: idxPath,
      metaPath: metaPath,
      size: meta.size,
      digests: [],
    );
    await mf.writeAsString(
      jsonEncode({
        'finalPath': finalPath,
        'partPath': part.partPath,
        'size': meta.size,
        'blockSize': kBlockSize,
        'senderFp': senderFp,
        'rel': relPath,
        'created': DateTime.now().millisecondsSinceEpoch,
      }),
      flush: true,
    );
    await File(idxPath).writeAsString('', flush: true);
    return part;
  }

  /// Atomically claims a unique file name. `create(exclusive: true)` fails if the file exists,
  /// so two parallel transfers can never end up writing into the same file.
  static Future<String> _reserve(String desired) async {
    var candidate = desired;
    for (var i = 0; i < 5000; i++) {
      if (i > 0) candidate = '${p.withoutExtension(desired)} ($i)${p.extension(desired)}';
      if (File(candidate).existsSync() || Directory(candidate).existsSync()) continue;
      try {
        await File('$candidate.kdpart').create(exclusive: true);
        return candidate;
      } on FileSystemException {
        if (File('$candidate.kdpart').existsSync()) continue; // somebody else holds this name
        rethrow; // a real problem (permission, disk full ...)
      }
    }
    throw const FileSystemException('Could not find a free file name');
  }

  static Future<List<String>> _readLedger(File f) async {
    final out = <String>[];
    if (!f.existsSync()) return out;
    for (final line in await f.readAsLines()) {
      final parts = line.split(' ');
      // stop at the first torn or out-of-order line (e.g. a crash during a write)
      if (parts.length != 2 || int.tryParse(parts[0]) != out.length || parts[1].length != 64) break;
      out.add(parts[1]);
    }
    return out;
  }

  /// Removes partial files nobody resumed for [maxAge].
  static Future<void> cleanupStale(Duration maxAge) async {
    try {
      final cutoff = DateTime.now().subtract(maxAge);
      await for (final e in Directory(_dir).list()) {
        if (e is! File || !e.path.endsWith('.json')) continue;
        try {
          final m = jsonDecode(await e.readAsString()) as Map<String, dynamic>;
          final created = DateTime.fromMillisecondsSinceEpoch((m['created'] as num).toInt());
          if (created.isBefore(cutoff)) {
            await _quietDelete(m['partPath'] as String);
            await _quietDelete(e.path.replaceFirst(RegExp(r'\.json$'), '.idx'));
            await _quietDelete(e.path);
          }
        } catch (_) {
          await _quietDelete(e.path);
        }
      }
    } catch (_) {}
  }
}
