import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../util.dart';

/// Generic single-field prompt. Returns the trimmed text, or null if cancelled.
Future<String?> textPrompt(
  BuildContext context, {
  required String title,
  String? label,
  bool obscure = false,
  TextInputType? keyboard,
  int maxLines = 1,
  bool paste = false,
  String okLabel = 'OK',
}) {
  final ctl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        obscureText: obscure,
        keyboardType: keyboard,
        maxLines: maxLines,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v.trim()) : null,
      ),
      actions: [
        if (paste)
          TextButton(
            onPressed: () async {
              final d = await Clipboard.getData(Clipboard.kTextPlain);
              if (d?.text != null) ctl.text = d!.text!;
            },
            child: const Text('Paste'),
          ),
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(okLabel)),
      ],
    ),
  );
}

Future<String?> promptPin(BuildContext context, String alias, {bool wrong = false}) => textPrompt(
      context,
      title: 'PIN required',
      label: wrong ? 'Wrong PIN, try again' : 'Enter the PIN set on $alias',
      obscure: true,
      keyboard: TextInputType.number,
      okLabel: 'Send',
    );

/// Returns (accepted, alwaysTrust).
Future<(bool, bool)> showIncomingDialog(BuildContext context, IncomingRequest r) async {
  final res = await showDialog<(bool, bool)>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _IncomingDialog(r),
  );
  return res ?? (false, false);
}

class _IncomingDialog extends StatefulWidget {
  const _IncomingDialog(this.r);
  final IncomingRequest r;
  @override
  State<_IncomingDialog> createState() => _IncomingDialogState();
}

class _IncomingDialogState extends State<_IncomingDialog> {
  bool _trust = false;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    // Auto-decline after 60 s (the sender stops waiting after 90 s).
    _timeout = Timer(const Duration(seconds: 60), () {
      if (mounted) Navigator.pop(context, (false, false));
    });
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final isText = r.text != null;
    const risky = ['.apk', '.exe', '.msi', '.bat', '.cmd', '.ps1', '.vbs', '.js', '.jar', '.scr', '.lnk', '.com'];
    final hasProgram = !isText && r.files.any((f) => risky.any((e) => f.fileName.toLowerCase().endsWith(e)));
    return AlertDialog(
      title: Text(isText ? 'Text from ${r.sender.alias}' : '${r.sender.alias} wants to send you'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isText)
              SelectableText(r.text!.length > 500 ? '${r.text!.substring(0, 500)}…' : r.text!)
            else ...[
              Text('${r.files.length} file(s) · ${fmtBytes(r.totalBytes)}'),
              const SizedBox(height: 8),
              for (final f in r.files.take(5)) Text('• ${f.relativePath}', maxLines: 1, overflow: TextOverflow.ellipsis),
              if (r.files.length > 5) Text('… and ${r.files.length - 5} more'),
            ],
            if (hasProgram)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Warning: this includes program files (apps or scripts). Only accept them from someone you know and trust.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _trust,
              onChanged: (v) => setState(() => _trust = v ?? false),
              title: const Text('Add to favorites'),
              subtitle: const Text('Auto-accept needs "Quick Save for Favorites"'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, (false, false)), child: const Text('Decline')),
        FilledButton(onPressed: () => Navigator.pop(context, (true, _trust)), child: const Text('Accept')),
      ],
    );
  }
}
