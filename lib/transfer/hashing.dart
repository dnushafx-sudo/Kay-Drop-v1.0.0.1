import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Files travel in blocks of 8 MiB. Memory use stays bounded: a couple of blocks per file.
const int kBlockSize = 8 * 1024 * 1024;

int blockCountFor(int size) => size == 0 ? 0 : (size + kBlockSize - 1) ~/ kBlockSize;

int blockLengthFor(int size, int index) {
  final rest = size - index * kBlockSize;
  return rest < kBlockSize ? rest : kBlockSize;
}

Uint8List hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

/// File fingerprint = SHA-256 over the concatenated SHA-256 digests of every block.
/// Every byte is hashed once per side and a damaged block can be pinpointed.
String fileDigestFromBlocks(List<String> blockDigests) {
  final b = BytesBuilder(copy: false);
  for (final d in blockDigests) {
    b.add(hexToBytes(d));
  }
  return sha256.convert(b.takeBytes()).toString();
}

/// SHA-256 of one block, computed in a worker isolate so the UI never stutters.
Future<String> hashBlockIsolated(Uint8List bytes) async {
  if (bytes.length < 256 * 1024) return sha256.convert(bytes).toString();
  final ttd = TransferableTypedData.fromList([bytes]);
  return Isolate.run(() => sha256.convert(ttd.materialize().asUint8List()).toString());
}

/// Re-reads a file from disk and returns its [fileDigestFromBlocks] value (run inside an isolate).
Future<String> computeFileDigest(String path) async {
  final raf = await File(path).open();
  try {
    final blocks = <String>[];
    while (true) {
      final b = await raf.read(kBlockSize);
      if (b.isEmpty) break;
      blocks.add(sha256.convert(b).toString());
    }
    return fileDigestFromBlocks(blocks);
  } finally {
    await raf.close();
  }
}
