import 'dart:async';
import 'dart:io';

/// Why a transfer failed. Names double as the wire error codes between devices.
enum FailKind {
  timeout,
  checksum,
  diskFull,
  connectionLost,
  permission,
  rejected,
  cancelled,
  fileMissing,
  sourceChanged,
  incomplete,
  pinWrong,
  tooManyAttempts,
  busy,
  security,
  protocol,
  unknown,
}

FailKind kindFromName(String? name) {
  for (final k in FailKind.values) {
    if (k.name == name) return k;
  }
  return FailKind.unknown;
}

class TransferFailure {
  const TransferFailure(this.kind, [this.detail]);
  final FailKind kind;
  final String? detail;

  String get title => switch (kind) {
        FailKind.timeout => 'Timed out',
        FailKind.checksum => 'Checksum mismatch',
        FailKind.diskFull => 'Not enough storage',
        FailKind.connectionLost => 'Connection lost',
        FailKind.permission => 'Permission denied',
        FailKind.rejected => 'Declined',
        FailKind.cancelled => 'Cancelled',
        FailKind.fileMissing => 'File not found',
        FailKind.sourceChanged => 'File changed while sending',
        FailKind.incomplete => 'Incomplete transfer',
        FailKind.pinWrong => 'PIN problem',
        FailKind.tooManyAttempts => 'Too many attempts',
        FailKind.busy => 'Receiver busy',
        FailKind.security => 'Security check failed',
        FailKind.protocol => 'Invalid or incompatible request',
        FailKind.unknown => 'Transfer failed',
      };

  String get hint => switch (kind) {
        FailKind.timeout => 'The other device stopped responding. Keep both apps open on the same Wi-Fi, then retry.',
        FailKind.checksum => 'The data arrived damaged and was discarded; nothing corrupt was kept. Retry. If it repeats, check the storage and Wi-Fi of both devices.',
        FailKind.diskFull => 'Free up space on the receiving device (or choose another save folder) and retry.',
        FailKind.connectionLost => 'Wi-Fi dropped or the other app was closed. Retry continues where it stopped.',
        FailKind.permission => 'Allow storage access, close programs that use the file, or pick another save folder.',
        FailKind.rejected => 'The other device declined or did not answer in time. Ask them to accept, then retry.',
        FailKind.cancelled => 'The transfer was cancelled.',
        FailKind.fileMissing => 'The source file was moved or deleted.',
        FailKind.sourceChanged => 'The file was modified during sending. Send it again once it is no longer changing.',
        FailKind.incomplete => 'The sender stopped. Partial data is kept so the sender can resume it.',
        FailKind.pinWrong => 'Enter the PIN that is set on the receiving device.',
        FailKind.tooManyAttempts => 'Too many wrong PINs. Wait a while and try again.',
        FailKind.busy => 'The receiver is handling other requests. Try again in a moment.',
        FailKind.security => 'The other device presented a different certificate. Refresh the device list. If it keeps happening, someone may be impersonating it.',
        FailKind.protocol => 'Both devices must run a compatible version of KAY Drop. Update them to the same version.',
        FailKind.unknown => 'Something unexpected happened. Retry; the details may help.',
      };

  Map<String, dynamic> toJson() => {'kind': kind.name, if (detail != null) 'detail': detail};

  factory TransferFailure.fromJson(Map<String, dynamic> j) =>
      TransferFailure(kindFromName(j['kind'] as String?), j['detail'] as String?);

  @override
  String toString() => (detail == null || detail!.isEmpty) ? title : '$title: $detail';
}

class TransferException implements Exception {
  TransferException(this.failure, {this.pinRequired = false, this.pinWrong = false});
  final TransferFailure failure;
  final bool pinRequired;
  final bool pinWrong;
  bool get pinProblem => pinRequired || pinWrong;
  @override
  String toString() => failure.toString();
}

/// Maps file-system errors (disk full, access denied, ...) to a user-readable failure.
TransferFailure classifyFsError(FileSystemException e, [String? file]) {
  final code = e.osError?.errorCode;
  final name = file == null ? '' : ' ($file)';
  // ENOSPC 28 (Linux/Android); ERROR_DISK_FULL 112 / ERROR_HANDLE_DISK_FULL 39 (Windows)
  if (code == 28 || code == 112 || code == 39) return TransferFailure(FailKind.diskFull, 'The disk is full$name');
  // EPERM 1, EACCES 13, EROFS 30; Windows ACCESS_DENIED 5 / SHARING_VIOLATION 32
  if (code == 1 || code == 13 || code == 30 || code == 5 || code == 32) {
    return TransferFailure(FailKind.permission, '${e.osError?.message ?? e.message}$name');
  }
  // ENOENT 2; Windows FILE_NOT_FOUND 2 / PATH_NOT_FOUND 3
  if (code == 2 || code == 3) return TransferFailure(FailKind.fileMissing, file ?? e.path ?? '');
  return TransferFailure(FailKind.unknown, '${e.osError?.message ?? e.message}$name');
}

String _socketDetail(SocketException e) {
  final c = e.osError?.errorCode;
  if (c == 104 || c == 10054) return 'connection reset by the other device';
  if (c == 110 || c == 10060) return 'connection timed out';
  if (c == 111 || c == 10061) return 'connection refused (is KAY Drop open and receiving?)';
  if (c == 113 || c == 101 || c == 10051 || c == 10065) return 'device not reachable on this network';
  if (c == 32 || c == 10053) return 'connection closed unexpectedly';
  return e.osError?.message ?? e.message;
}

TransferFailure classifyError(Object e) {
  if (e is TransferException) return e.failure;
  if (e is TimeoutException) return const TransferFailure(FailKind.timeout);
  if (e is HandshakeException || e is TlsException) {
    return const TransferFailure(FailKind.security, "The other device's certificate does not match");
  }
  if (e is FileSystemException) return classifyFsError(e);
  if (e is SocketException) return TransferFailure(FailKind.connectionLost, _socketDetail(e));
  if (e is HttpException) return TransferFailure(FailKind.connectionLost, e.message);
  return TransferFailure(FailKind.unknown, e.toString());
}
