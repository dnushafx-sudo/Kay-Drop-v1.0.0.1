import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// Version of the stored data layout.
///   1 = history lived inside SharedPreferences (builds up to 1.0.x)
///   2 = history lives in <app data>/history.json, entries carry failure reasons and retry info
const int kSchemaVersion = 2;

/// Upgrades user data in place. Rules that protect users' History and paired devices:
///  * old data is never deleted (a backup copy stays next to the new file)
///  * data written by a NEWER app version is left untouched (no downgrade damage)
///  * all user data lives in the user's profile folders, never in the install folder, so replacing
///    the program files (update) cannot touch it
class Migrator {
  static Future<void> run(SharedPreferences prefs, String dataDir) async {
    final stored = prefs.getInt('schemaVersion') ?? 1;
    if (stored > kSchemaVersion) return;
    if (stored < 2) await _v1ToV2(prefs, dataDir);
    if (stored != kSchemaVersion) await prefs.setInt('schemaVersion', kSchemaVersion);
  }

  static Future<void> _v1ToV2(SharedPreferences prefs, String dataDir) async {
    final raw = prefs.getString('history');
    if (raw == null) return;
    try {
      await File(p.join(dataDir, 'history_v1_backup.json')).writeAsString(raw, flush: true);
      final target = File(p.join(dataDir, 'history.json'));
      if (!target.existsSync()) {
        final list = (jsonDecode(raw) as List).cast<Map>();
        await target.writeAsString(jsonEncode({'schema': 2, 'entries': list}), flush: true);
      }
    } catch (_) {
      // keep the old data; HistoryStore starts empty rather than failing the app start
    }
  }
}
