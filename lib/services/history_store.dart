import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models.dart';
import 'migrations.dart';

/// Transfer history, stored as JSON in the app's data folder (survives app updates).
/// Writes are atomic (temp file + rename) so a crash can never leave a half-written file.
class HistoryStore extends ChangeNotifier {
  HistoryStore(this.dir);
  final String dir;
  List<HistoryEntry> entries = [];
  Timer? _timer;

  File get _file => File(p.join(dir, 'history.json'));

  Future<void> load() async {
    try {
      if (!_file.existsSync()) return;
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      entries = (j['entries'] as List)
          .map((e) => HistoryEntry.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
    } catch (_) {
      try {
        await _file.copy('${_file.path}.corrupt'); // keep the damaged file for inspection
      } catch (_) {}
      entries = [];
    }
  }

  void add(HistoryEntry e) {
    entries.insert(0, e);
    if (entries.length > 300) entries.removeRange(300, entries.length);
    _scheduleSave();
    notifyListeners();
  }

  void removeWhere(bool Function(HistoryEntry) test) {
    entries.removeWhere(test);
    _scheduleSave();
    notifyListeners();
  }

  void clear() => removeWhere((_) => true);

  void _scheduleSave() {
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 1), () => flush());
  }

  Future<void> flush() async {
    _timer?.cancel();
    try {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({'schema': kSchemaVersion, 'entries': entries.map((e) => e.toJson()).toList()}),
        flush: true,
      );
      await tmp.rename(_file.path);
    } catch (_) {}
  }
}
