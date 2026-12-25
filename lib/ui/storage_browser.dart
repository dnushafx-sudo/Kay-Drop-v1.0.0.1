import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../util.dart';
import 'theme.dart';

/// Android-only file browser that returns the ORIGINAL file paths (no temporary copy),
/// so multi-GB files can be sent without needing extra free space or waiting for a copy.
/// Needs the "All files access" permission.
class StorageBrowserPage extends StatefulWidget {
  const StorageBrowserPage({super.key, this.startFolder});
  final String? startFolder; // e.g. 'Download' or 'DCIM'

  @override
  State<StorageBrowserPage> createState() => _StorageBrowserPageState();
}

class _StorageBrowserPageState extends State<StorageBrowserPage> {
  static const _root = '/storage/emulated/0';
  static const _shortcuts = ['Download', 'DCIM', 'Movies', 'Pictures', 'Documents', 'Music'];

  String _path = _root;
  List<FileSystemEntity> _items = [];
  final Map<String, int> _sizes = {};
  final Set<String> _picked = {};
  bool _loading = true;
  bool _granted = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<bool> _hasAccess() async =>
      await Permission.manageExternalStorage.isGranted || await Permission.storage.isGranted;

  Future<void> _init() async {
    _granted = await _hasAccess();
    var start = _root;
    final f = widget.startFolder;
    if (f != null && Directory(p.join(_root, f)).existsSync()) start = p.join(_root, f);
    if (!mounted) return;
    if (_granted) {
      await _open(start);
    } else {
      setState(() => _loading = false);
    }
  }

  Future<void> _requestAccess() async {
    await Permission.manageExternalStorage.request();
    if (!await _hasAccess()) await Permission.storage.request();
    await _init();
  }

  Future<void> _open(String path) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final all = await Directory(path).list(followLinks: false).toList();
      final sizes = <String, int>{};
      final shown = <FileSystemEntity>[];
      for (final e in all) {
        if (p.basename(e.path).startsWith('.')) continue; // hide dot-files
        if (e is File) {
          try {
            sizes[e.path] = e.lengthSync();
          } catch (_) {
            continue;
          }
        }
        shown.add(e);
      }
      shown.sort((a, b) {
        final ad = a is Directory;
        final bd = b is Directory;
        if (ad != bd) return ad ? -1 : 1;
        return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
      });
      if (!mounted) return;
      setState(() {
        _path = path;
        _items = shown;
        _sizes
          ..clear()
          ..addAll(sizes);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Cannot open this folder ($e)';
        _loading = false;
      });
    }
  }

  void _up() {
    if (_path == _root || !_granted) {
      Navigator.pop(context);
    } else {
      _open(p.dirname(_path));
    }
  }

  void _toggle(String path) => setState(() => _picked.contains(path) ? _picked.remove(path) : _picked.add(path));

  @override
  Widget build(BuildContext context) {
    final muted = mutedColor(context);
    final title = _path == _root ? 'Internal storage' : p.relative(_path, from: _root);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: _up),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_picked.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(onPressed: () => Navigator.pop(context, _picked.toList()), child: Text('Done (${_picked.length})')),
            ),
        ],
      ),
      body: !_granted
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.sd_storage_outlined, size: 48, color: muted),
                  const SizedBox(height: 16),
                  const Text(
                    'Allow "All files access" so KAY Drop can send big files directly, without making a copy first.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 20),
                  FilledButton(onPressed: _requestAccess, child: const Text('Allow access')),
                ]),
              ),
            )
          : _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
                  : ListView.builder(
                      itemCount: _items.length + 1,
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return SizedBox(
                            height: 52,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              children: [
                                for (final name in _shortcuts)
                                  if (Directory(p.join(_root, name)).existsSync())
                                    Padding(
                                      padding: const EdgeInsets.only(right: 8),
                                      child: ActionChip(label: Text(name), onPressed: () => _open(p.join(_root, name))),
                                    ),
                              ],
                            ),
                          );
                        }
                        final e = _items[i - 1];
                        final name = p.basename(e.path);
                        if (e is Directory) {
                          return ListTile(
                            leading: const Icon(Icons.folder_rounded),
                            title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () => _open(e.path),
                          );
                        }
                        return ListTile(
                          leading: const Icon(Icons.insert_drive_file_outlined),
                          title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(fmtBytes(_sizes[e.path] ?? 0)),
                          trailing: Checkbox(value: _picked.contains(e.path), onChanged: (_) => _toggle(e.path)),
                          onTap: () => _toggle(e.path),
                        );
                      },
                    ),
    );
  }
}
