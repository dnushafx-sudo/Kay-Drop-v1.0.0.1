import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart';

/// SHA-256 fingerprint (hex) of a DER encoded certificate.
String fingerprintOf(List<int> der) => sha256.convert(der).toString();

/// Generates (once) and loads this device's self-signed TLS identity.
///
/// Trust model (same idea as LocalSend): there is no CA. Each device's identity is the
/// SHA-256 fingerprint of its certificate. It is announced over discovery, and a sender
/// refuses to talk to a server whose certificate does not match that fingerprint.
class CertService {
  late final String fingerprint;
  late final SecurityContext context;

  Future<void> ensure() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final certFile = File(p.join(dir.path, 'kaydrop_cert.pem'));
    final keyFile = File(p.join(dir.path, 'kaydrop_key.pem'));

    if (!certFile.existsSync() || !keyFile.existsSync()) {
      // RSA keygen in pure Dart takes a few seconds -> do it off the UI isolate.
      final pair = await Isolate.run(_generate);
      await certFile.writeAsString(pair.$1);
      await keyFile.writeAsString(pair.$2);
    }

    final certPem = await certFile.readAsString();
    final keyPem = await keyFile.readAsString();
    fingerprint = fingerprintOf(CryptoUtils.getBytesFromPEMString(certPem));
    context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(certPem))
      ..usePrivateKeyBytes(utf8.encode(keyPem));
  }
}

(String, String) _generate() {
  final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
  final priv = pair.privateKey as RSAPrivateKey;
  final pub = pair.publicKey as RSAPublicKey;
  final csr = X509Utils.generateRsaCsrPem({'CN': 'KAY Drop', 'O': 'KAY Drop'}, priv, pub);
  final cert = X509Utils.generateSelfSignedCertificate(priv, csr, 3650); // 10 years
  return (cert, CryptoUtils.encodeRSAPrivateKeyToPem(priv));
}
