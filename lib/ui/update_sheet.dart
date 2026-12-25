import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../services/update_service.dart';
import '../util.dart';
import '../version.dart';
import 'theme.dart';

/// "Check for updates" flow (bottom sheet): check, show notes, download + verify, install.
Future<void> showUpdateFlow(BuildContext context, AppState app) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _UpdateSheet(app: app),
    );

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet({required this.app});
  final AppState app;
  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  // checking | uptodate | available | downloading | installed | permission | error
  String _phase = 'checking';
  ReleaseInfo? _release;
  ReleaseAsset? _asset;
  String _message = '';
  double _progress = 0;
  String _progressText = '';

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() => _phase = 'checking');
    try {
      final r = await widget.app.updater.fetchLatest();
      if (!mounted) return;
      if (r == null) {
        setState(() {
          _phase = 'uptodate';
          _message = 'No release has been published yet.';
        });
      } else if (!widget.app.updater.isNewer(r)) {
        setState(() {
          _phase = 'uptodate';
          _message = 'You have the latest version.';
        });
      } else {
        final a = await widget.app.updater.pickAsset(r);
        if (!mounted) return;
        setState(() {
          _release = r;
          _asset = a;
          _phase = 'available';
          _message = a == null ? 'This release has no file for this device.' : '';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = 'error';
        _message = 'Could not check for updates.\n$e\n\nThis needs an internet connection; transfers never do.';
      });
    }
  }

  Future<void> _install() async {
    final r = _release!;
    final a = _asset!;
    setState(() {
      _phase = 'downloading';
      _progress = 0;
      _progressText = 'Starting download...';
    });
    try {
      final f = await widget.app.updater.download(r, a, (got, total) {
        if (!mounted) return;
        setState(() {
          _progress = total > 0 ? got / total : 0;
          _progressText = '${fmtBytes(got)} of ${total > 0 ? fmtBytes(total) : '?'} (verified when finished)';
        });
      });
      final res = await widget.app.updater.install(f);
      if (!mounted) return;
      switch (res) {
        case InstallResult.started:
          if (Platform.isWindows) {
            await widget.app.history.flush(); // make sure history is on disk before the app closes
            exit(0);
          }
          setState(() {
            _phase = 'installed';
            _message = 'The Android installer is open. Confirm the update there. Your history, settings and paired devices are kept.';
          });
        case InstallResult.needsPermission:
          setState(() {
            _phase = 'permission';
            _message = 'Allow "Install unknown apps" for KAY Drop in the screen that just opened, come back and press Install again.';
          });
        case InstallResult.failed:
          setState(() {
            _phase = 'error';
            _message = 'The installer could not be started.';
          });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = 'error';
        _message = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final muted = mutedColor(context);
    final r = _release;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Updates', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('Installed: v$kAppVersion (build $kBuildNumber)', style: TextStyle(color: muted)),
              const SizedBox(height: 16),
              if (_phase == 'checking') const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
              if (_phase == 'uptodate') ...[
                Row(children: [
                  Icon(Icons.check_circle_rounded, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(child: Text(_message)),
                ]),
              ],
              if (_phase == 'available' && r != null) ...[
                Text('Version ${r.label} is available', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                if (_asset != null) Text('${_asset!.name}  ·  ${fmtBytes(_asset!.size)}', style: TextStyle(color: muted)),
                const SizedBox(height: 12),
                if (r.notes.trim().isNotEmpty) Text(r.notes.length > 700 ? '${r.notes.substring(0, 700)}...' : r.notes),
                if (_message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_message, style: TextStyle(color: Theme.of(context).colorScheme.error))),
                const SizedBox(height: 16),
                FilledButton.icon(onPressed: _asset == null ? null : _install, icon: const Icon(Icons.system_update_alt_rounded), label: const Text('Download and install')),
              ],
              if (_phase == 'downloading') ...[
                LinearProgressIndicator(value: _progress == 0 ? null : _progress, minHeight: 8),
                const SizedBox(height: 8),
                Text(_progressText, style: TextStyle(color: muted)),
              ],
              if (_phase == 'installed') Text(_message),
              if (_phase == 'permission') ...[
                Text(_message),
                const SizedBox(height: 12),
                FilledButton(onPressed: _install, child: const Text('Install')),
              ],
              if (_phase == 'error') ...[
                SelectableText(_message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: _check, child: const Text('Try again')),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
