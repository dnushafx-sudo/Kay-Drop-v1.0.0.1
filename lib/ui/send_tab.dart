import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models.dart';
import '../util.dart';
import 'dialogs.dart';
import 'storage_browser.dart';
import 'theme.dart';

/// Choose what to send (files, media, folder, APK, text, clipboard), then tap a nearby device.
class SendTab extends StatefulWidget {
  const SendTab({super.key, required this.app, required this.onSent, required this.onOpenSettings});
  final AppState app;
  final VoidCallback onSent;
  final VoidCallback onOpenSettings;
  @override
  State<SendTab> createState() => _SendTabState();
}

class _SendTabState extends State<SendTab> {
  AppState get app => widget.app;

  final Map<String, List<FileMeta>> _byType = {};
  String? _text;
  String _textSource = 'Text';
  int _nextId = 0;
  bool _favOnly = false;

  static const _tiles = [
    ('File', 'Documents', Icons.insert_drive_file_outlined),
    ('Media', 'Photos & video', Icons.image_outlined),
    ('Paste', 'Clipboard', Icons.content_paste_rounded),
    ('Text', 'Quick note', Icons.text_fields_rounded),
    ('Folder', 'Directories', Icons.folder_outlined),
    ('App', 'APK / installer', Icons.apps_rounded),
  ];

  List<FileMeta> get _files => _byType.values.expand((l) => l).toList();

  List<String> get _types => [
        for (final e in _byType.entries)
          if (e.value.isNotEmpty) e.key,
        if (_text != null) _textSource,
      ];

  void _clear() => setState(() {
        _byType.clear();
        _text = null;
        _nextId = 0;
      });

  Future<void> _tap(String type) async {
    switch (type) {
      case 'Paste':
        final clip = await Clipboard.getData(Clipboard.kTextPlain);
        final pasted = clip?.text?.trim();
        if (pasted == null || pasted.isEmpty) {
          app.toast('Clipboard is empty');
          return;
        }
        setState(() {
          _text = pasted;
          _textSource = 'Paste';
        });
        return;
      case 'Text':
        final note = await textPrompt(context, title: 'Quick note', label: 'Text or link', maxLines: 6, paste: true, okLabel: 'Use');
        if (note != null && note.isNotEmpty) {
          setState(() {
            _text = note;
            _textSource = 'Text';
          });
        }
        return;
    }

    List<String> paths = [];
    try {
      if ((type == 'File' || type == 'Media') && Platform.isAndroid) {
        final choice = await _askSource();
        if (choice == null || !mounted) return;
        if (choice == 'browse') {
          final r = await Navigator.of(context).push<List<String>>(
            MaterialPageRoute(builder: (_) => StorageBrowserPage(startFolder: type == 'Media' ? 'DCIM' : 'Download')),
          );
          paths = r ?? [];
        } else {
          paths = await _systemPicker(type);
        }
      } else {
        paths = await _systemPicker(type);
      }
    } catch (e) {
      app.toast('File picker error: $e');
      return;
    }
    if (paths.isEmpty) return;

    final metas = await buildMetas(paths, start: _nextId);
    if (!mounted) return;
    if (metas.isEmpty) {
      app.toast('Could not read those files. On Android, allow "All files access" in Settings for folders.');
      return;
    }
    _nextId += metas.length;
    setState(() => _byType[type] = [...?_byType[type], ...metas]);
  }

  /// Android: the system picker first copies the chosen file into the app cache, which fails
  /// or takes very long for multi-GB files. "Browse storage" sends the original file instead.
  Future<String?> _askSource() => showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: const Text('Browse storage'),
              subtitle: const Text('Best for big files (1 GB and more). Sends the original, no copy.'),
              onTap: () => Navigator.pop(c, 'browse'),
            ),
            ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: const Text('Android file picker'),
              subtitle: const Text('Makes a temporary copy first, so big files can fail.'),
              onTap: () => Navigator.pop(c, 'picker'),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      );

  Future<List<String>> _systemPicker(String type) async {
    FilePickerResult? r;
    if (type == 'File') {
      r = await FilePicker.platform.pickFiles(allowMultiple: true);
    } else if (type == 'Media') {
      r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.media);
    } else if (type == 'App') {
      r = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: Platform.isAndroid ? ['apk'] : ['apk', 'exe', 'msi'],
      );
    } else if (type == 'Folder') {
      final dir = await FilePicker.platform.getDirectoryPath();
      return dir == null ? [] : [dir];
    }
    if (r == null) return []; // cancelled
    final ok = r.paths.whereType<String>().toList();
    if (ok.isEmpty) {
      app.toast('Android could not prepare that file. Free up storage, or use "Browse storage" for big files.');
    }
    return ok;
  }

  Future<void> _addByIp() async {
    final ip = await textPrompt(context, title: 'Add device by IP', label: 'e.g. 192.168.1.23', keyboard: TextInputType.number);
    if (ip == null || ip.isEmpty) return;
    if (!isPrivateIPv4(ip)) {
      app.toast('Only local network addresses (like 192.168.x.x) are allowed');
      return;
    }
    final d = await app.client.fetchInfo(ip, timeout: const Duration(seconds: 2));
    if (d == null) {
      app.toast('No KAY Drop device found at $ip');
    } else {
      app.upsertPeer(d, viaScan: true);
    }
  }

  void _send(Device d) {
    final files = _files;
    final text = _text;
    if (files.isEmpty && text == null) {
      app.toast('Select something to send first');
      return;
    }
    widget.onSent(); // switch to the Receive tab to watch progress
    (() async {
      if (text != null) await app.sendText(d, text);
      if (files.isNotEmpty) await app.sendFiles(d, files);
    })();
  }

  void _toggleFavorite(Device d, bool fav) {
    if (fav) {
      app.settings.untrust(d.fingerprint);
      app.toast('${d.alias} removed from favorites');
    } else {
      app.settings.trust(d.fingerprint, d.alias);
      app.toast('${d.alias} added to favorites');
    }
  }

  void _showSelection() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => StatefulBuilder(builder: (ctx, setSheet) {
        final files = _files;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                if (_text != null)
                  ListTile(
                    leading: const Icon(Icons.text_fields_rounded),
                    title: Text(_text!, maxLines: 3, overflow: TextOverflow.ellipsis),
                    subtitle: Text(_textSource),
                    trailing: IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        setState(() => _text = null);
                        setSheet(() {});
                      },
                    ),
                  ),
                for (final f in files.take(300))
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.insert_drive_file_outlined),
                    title: Text(f.relativePath, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(fmtBytes(f.size)),
                    trailing: IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        setState(() {
                          for (final l in _byType.values) {
                            l.removeWhere((x) => x.id == f.id);
                          }
                        });
                        setSheet(() {});
                      },
                    ),
                  ),
                if (files.length > 300) Padding(padding: const EdgeInsets.all(12), child: Text('… and ${files.length - 300} more files')),
                if (_text == null && files.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('Nothing selected'))),
              ],
            ),
          ),
        );
      }),
    );
  }

  Widget _tile(BuildContext context, (String, String, IconData) t) {
    final selected = _types.contains(t.$1);
    final cs = Theme.of(context).colorScheme;
    return SoftCard(
      selected: selected,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      onTap: () => _tap(t.$1),
      child: Stack(alignment: Alignment.centerLeft, children: [
        Row(children: [
          IconBox(icon: t.$3, active: selected),
          const SizedBox(width: 12),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t.$1, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
              Text(t.$2, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: mutedColor(context), fontSize: 13)),
            ]),
          ),
        ]),
        if (selected)
          Positioned(
            top: 10,
            right: 0,
            child: CircleAvatar(radius: 11, backgroundColor: cs.primary, child: Icon(Icons.check_rounded, size: 15, color: cs.onPrimary)),
          ),
      ]),
    );
  }

  Widget _device(BuildContext context, Device d) {
    final primary = Theme.of(context).colorScheme.primary;
    final fav = app.settings.trusted.containsKey(d.fingerprint);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SoftCard(
        onTap: () => _send(d),
        onLongPress: () => _toggleFavorite(d, fav),
        child: Row(children: [
          Stack(children: [
            IconBox(icon: d.isMobile ? Icons.smartphone_rounded : Icons.desktop_windows_outlined, size: 56, active: true),
            Positioned(
              bottom: 2,
              right: 2,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(shape: BoxShape.circle, color: primary, border: Border.all(color: cardColor(context), width: 2)),
              ),
            ),
          ]),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(d.alias, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
                if (fav) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(Icons.favorite_rounded, size: 16, color: primary)),
              ]),
              Text('${d.platformLabel} · ${d.ip}', style: TextStyle(color: mutedColor(context))),
            ]),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(color: primary.withAlpha(36), borderRadius: BorderRadius.circular(20)),
            child: Text('Available', style: TextStyle(color: primary, fontWeight: FontWeight.w700, fontSize: 13)),
          ),
          Icon(Icons.chevron_right_rounded, color: mutedColor(context)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final muted = mutedColor(context);
    return Scaffold(
      body: SafeArea(
        child: PageBody(
          child: ListenableBuilder(
            listenable: app,
            builder: (context, _) {
              final types = _types;
              final total = _files.fold<int>(0, (a, f) => a + f.size);
              var peers = app.peers.values.toList()..sort((a, b) => a.alias.compareTo(b.alias));
              if (_favOnly) peers = peers.where((d) => app.settings.trusted.containsKey(d.fingerprint)).toList();
              final summaryTitle = '${types.length} item type${types.length == 1 ? '' : 's'} selected';
              final summarySub = types.join(', ') + (_files.isEmpty ? '' : ' · ${_files.length} file(s) · ${fmtBytes(total)}');

              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: [
                  const SectionLabel('Share securely'),
                  const SizedBox(height: 4),
                  Text('Send', style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 24),
                  Row(children: [
                    Text('Selection', style: Theme.of(context).textTheme.titleLarge),
                    const Spacer(),
                    if (types.isNotEmpty) TextButton(onPressed: _clear, child: const Text('Clear')),
                  ]),
                  const SizedBox(height: 8),
                  GridView(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      mainAxisExtent: 96,
                    ),
                    children: [for (final t in _tiles) _tile(context, t)],
                  ),
                  if (types.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    SoftCard(
                      selected: true,
                      onTap: _showSelection,
                      child: Row(children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: Theme.of(context).colorScheme.primary,
                          child: Text('${types.length}', style: TextStyle(fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onPrimary)),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(summaryTitle, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
                            Text(summarySub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: muted)),
                          ]),
                        ),
                        Icon(Icons.chevron_right_rounded, color: muted),
                      ]),
                    ),
                  ],
                  const SizedBox(height: 28),
                  const SectionLabel('On your network'),
                  const SizedBox(height: 4),
                  Row(children: [
                    Text('Nearby devices', style: Theme.of(context).textTheme.headlineSmall),
                    const Spacer(),
                    if (app.scanning) const Padding(padding: EdgeInsets.only(right: 8), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
                    IconButton(tooltip: 'Refresh', icon: const Icon(Icons.sync_rounded), onPressed: app.refresh),
                    IconButton(tooltip: 'Add by IP', icon: const Icon(Icons.add_link_rounded), onPressed: _addByIp),
                    IconButton(
                      tooltip: 'Favorites only',
                      icon: Icon(_favOnly ? Icons.favorite_rounded : Icons.favorite_border_rounded),
                      onPressed: () => setState(() => _favOnly = !_favOnly),
                    ),
                    IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: widget.onOpenSettings),
                  ]),
                  const SizedBox(height: 8),
                  if (peers.isEmpty && _favOnly)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(
                        'No favorite devices nearby. Long-press a device to add it to favorites.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: muted),
                      ),
                    ),
                  for (final d in peers) _device(context, d),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
