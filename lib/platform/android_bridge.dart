import 'dart:io';

import 'package:flutter/services.dart';

/// Thin wrapper around the Android-only native helpers in MainActivity / TransferService.
/// Every call is safe to make on other platforms (it simply does nothing).
class AndroidBridge {
  static const _ch = MethodChannel('kaydrop/multicast');

  static bool get available => Platform.isAndroid;

  static Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    if (!available) return null;
    try {
      return await _ch.invokeMethod<T>(method, args);
    } catch (_) {
      return null;
    }
  }

  /// Foreground service + wake lock + Wi-Fi lock: keeps transfers alive with the screen off.
  static Future<void> startService(String text) => _call<void>('startService', {'text': text});
  static Future<void> updateService(String text) => _call<void>('updateService', {'text': text});
  static Future<void> stopService() => _call<void>('stopService');

  static Future<bool> isIgnoringBatteryOptimizations() async => (await _call<bool>('isIgnoringBattery')) ?? true;
  static Future<void> requestIgnoreBatteryOptimizations() => _call<void>('requestIgnoreBattery');

  /// Returns 'started', 'needs_permission' or 'missing'.
  static Future<String> installApk(String path) async => (await _call<String>('installApk', {'path': path})) ?? 'error';

  static Future<List<String>> supportedAbis() async {
    final r = await _call<List<Object?>>('abis');
    return r?.whereType<String>().toList() ?? const [];
  }

  static Future<void> openUrl(String url) async {
    if (Platform.isAndroid) {
      await _call<void>('openUrl', {'url': url});
    } else if (Platform.isWindows) {
      await Process.run('explorer.exe', [url]);
    }
  }
}
