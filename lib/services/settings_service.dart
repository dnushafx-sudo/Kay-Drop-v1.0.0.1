import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistent user settings. Call [load] once before use.
/// (Transfer history moved to HistoryStore in schema 2.)
class Settings extends ChangeNotifier {
  late SharedPreferences _p;
  SharedPreferences get prefs => _p;

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    if (!_p.containsKey('alias')) await _p.setString('alias', _randomAlias());
  }

  Future<void> _setBool(String key, bool v) async {
    await _p.setBool(key, v);
    notifyListeners();
  }

  // ---- device name
  String get alias => _p.getString('alias') ?? 'KAY Device';
  Future<void> setAlias(String v) async {
    if (v.trim().isEmpty) return;
    await _p.setString('alias', v.trim());
    notifyListeners();
  }

  // ---- appearance
  ThemeMode get themeMode => ThemeMode.values[_p.getInt('theme') ?? 0];
  Future<void> setTheme(ThemeMode m) async {
    await _p.setInt('theme', m.index);
    notifyListeners();
  }

  int get accentIndex => _p.getInt('accent') ?? 0;
  Future<void> setAccent(int i) async {
    await _p.setInt('accent', i);
    notifyListeners();
  }

  bool get animations => _p.getBool('animations') ?? true;
  Future<void> setAnimations(bool v) => _setBool('animations', v);

  // ---- receiving behaviour
  /// Accept every incoming transfer without asking (risky on shared Wi-Fi).
  bool get quickSaveAll => _p.getBool('quickSaveAll') ?? false;
  Future<void> setQuickSaveAll(bool v) => _setBool('quickSaveAll', v);

  /// Accept automatically from devices marked as favorites.
  bool get quickSaveFavorites => _p.getBool('quickSaveFavorites') ?? true;
  Future<void> setQuickSaveFavorites(bool v) => _setBool('quickSaveFavorites', v);

  /// Remove finished transfers from the live list after a few seconds.
  bool get autoFinish => _p.getBool('autoFinish') ?? true;
  Future<void> setAutoFinish(bool v) => _setBool('autoFinish', v);

  bool get saveHistory => _p.getBool('saveHistory') ?? true;
  Future<void> setSaveHistory(bool v) => _setBool('saveHistory', v);

  // ---- transfer limits (protect Wi-Fi and disk from saturation)
  int get maxJobs => (_p.getInt('maxJobs') ?? 2).clamp(1, 3);
  Future<void> setMaxJobs(int v) async {
    await _p.setInt('maxJobs', v);
    notifyListeners();
  }

  int get maxParallelFiles => (_p.getInt('maxParallelFiles') ?? 2).clamp(1, 4);
  Future<void> setMaxParallelFiles(int v) async {
    await _p.setInt('maxParallelFiles', v);
    notifyListeners();
  }

  // ---- updates (never automatic unless the user switches this on)
  bool get checkUpdatesOnStart => _p.getBool('checkUpdatesOnStart') ?? false;
  Future<void> setCheckUpdatesOnStart(bool v) => _setBool('checkUpdatesOnStart', v);

  /// fingerprint -> alias of favorite (paired) devices.
  Map<String, String> get trusted {
    final raw = _p.getString('trusted');
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, String>();
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveTrusted(Map<String, String> m) async {
    await _p.setString('trusted', jsonEncode(m));
    notifyListeners();
  }

  Future<void> trust(String fp, String alias) => _saveTrusted({...trusted, fp: alias});
  Future<void> untrust(String fp) => _saveTrusted({...trusted}..remove(fp));
  Future<void> clearTrusted() => _saveTrusted({});

  // ---- PIN (stored salted+hashed, never in clear text)
  bool get hasPin => (_p.getString('pinHash') ?? '').isNotEmpty;

  Future<void> setPin(String? pin) async {
    if (pin == null || pin.isEmpty) {
      await _p.remove('pinHash');
      await _p.remove('pinSalt');
    } else {
      final salt = _hex(16);
      await _p.setString('pinSalt', salt);
      await _p.setString('pinHash', _hash(salt, pin));
    }
    notifyListeners();
  }

  bool verifyPin(String pin) {
    final salt = _p.getString('pinSalt') ?? '';
    final a = _hash(salt, pin);
    final b = _p.getString('pinHash') ?? '';
    if (a.length != b.length) return false;
    var diff = 0; // constant-time comparison
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  String _hash(String salt, String pin) => sha256.convert(utf8.encode('$salt:$pin')).toString();

  // ---- save folder (null = platform default)
  String? get saveDir => _p.getString('saveDir');
  Future<void> setSaveDir(String? d) async {
    if (d == null) {
      await _p.remove('saveDir');
    } else {
      await _p.setString('saveDir', d);
    }
    notifyListeners();
  }

  static String _hex(int bytes) {
    final r = Random.secure();
    return List.generate(bytes, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static String _randomAlias() {
    const a = ['Swift', 'Calm', 'Bright', 'Brave', 'Cosmic', 'Lucky', 'Silent', 'Golden'];
    const n = ['Falcon', 'Tiger', 'Lotus', 'Otter', 'Comet', 'Panda', 'Heron', 'Orchid'];
    final r = Random();
    return '${a[r.nextInt(a.length)]} ${n[r.nextInt(n.length)]}';
  }
}
