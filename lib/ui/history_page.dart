import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import '../util.dart';
import 'theme.dart';

String _fmtTime(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.day}/${t.month}/${t.year}  ${two(t.hour)}:${two(t.minute)}';
}

/// Past transfers with filters, error details, retry and selective clean-up.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.app});
  final AppState app;
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  AppState get app => widget.app;
  final Set<String> _filters = {}; // done | failed | sent | received (empty = everything)

  bool _show(HistoryEntry e) {
    final status = <String>{'done', 'failed'}.intersection(_filters);
    final dir = <String>{'sent', 'received'}.intersection(_filters);
    if (status.isNotEmpty) {
      final key = e.ok ? 'done' : 'failed'; // cancelled counts as "failed" here
      if (!status.contains(key)) return false;
    }
    if (dir.isNotEmpty && !dir.contains(e.incoming ? 'received' : 'sent')) return false;
    return true;
  }

  Future<void> _confirmClearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear all history?'),
        content: const Text('This removes the list only. Received files are not deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok == true) app.history.clear();
  }

  void _details(HistoryEntry e) {
    final cs = Theme.of(context).colorScheme;
    final muted = mutedColor(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: ListView(padding: const EdgeInsets.fromLTRB(24, 0, 24, 24), shrinkWrap: true, children: [
            Text(e.title, style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text('${e.incoming ? 'Received from' : 'Sent to'} ${e.peer} · ${_fmtTime(e.time)}', style: TextStyle(color: muted)),
            const SizedBox(height: 16),
            _kv('Status', e.ok ? 'Completed and verified' : (e.status == 'cancelled' ? 'Cancelled' : 'Failed')),
            _kv('Size', e.ok ? fmtBytes(e.bytes) : '${fmtBytes(e.doneBytes)} of ${fmtBytes(e.bytes)} transferred'),
            if (e.speed > 0) _kv('Average speed', fmtSpeed(e.speed)),
            if (e.peak > 0) _kv('Top speed', fmtSpeed(e.peak)),
            if (e.failure != null) ...[
              const SizedBox(height: 12),
              Text(e.failure!.title, style: TextStyle(color: cs.error, fontWeight: FontWeight.w700, fontSize: 17)),
              if ((e.failure!.detail ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: SelectableText(e.failure!.detail!)),
              Padding(padding: const EdgeInsets.only(top: 6), child: Text(e.failure!.hint, style: TextStyle(color: muted))),
            ],
            if (e.files.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('${e.files.length} file(s)', style: const TextStyle(fontWeight: FontWeight.w600)),
              for (final f in e.files.take(15)) Text('• ${f.relativePath}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: muted, fontSize: 13)),
              if (e.files.length > 15) Text('... and ${e.files.length - 15} more', style: TextStyle(color: muted, fontSize: 13)),
            ],
            const SizedBox(height: 16),
            Row(children: [
              if (e.canRetry)
                FilledButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    final ok = await app.retryFromHistory(e);
                    if (ok) app.toast('Retrying ${e.title}...');
                  },
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry'),
                ),
              if (e.canRetry) const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () {
                  app.history.removeWhere((x) => x.id == e.id);
                  Navigator.pop(ctx);
                },
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('Remove'),
              ),
            ]),
            if (e.incoming && !e.ok)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('To retry, send the files again from the other device. Verified parts that were already received are kept and the transfer resumes.', style: TextStyle(color: muted, fontSize: 13)),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 120, child: Text(k, style: TextStyle(color: mutedColor(context)))),
          Expanded(child: Text(v)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final muted = mutedColor(context);
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final all = app.history.entries;
        final shown = all.where(_show).toList();
        final top = all.fold<double>(0, (a, e) => e.peak > a ? e.peak : a);
        final failedCount = all.where((e) => !e.ok).length;
        return Scaffold(
          appBar: AppBar(
            title: const Text('History'),
            actions: [
              PopupMenuButton<String>(
                tooltip: 'Clean up',
                onSelected: (v) {
                  if (v == 'failed') app.history.removeWhere((e) => !e.ok);
                  if (v == 'old') {
                    final cutoff = DateTime.now().subtract(const Duration(days: 30));
                    app.history.removeWhere((e) => e.time.isBefore(cutoff));
                  }
                  if (v == 'all') _confirmClearAll();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'failed', child: Text('Clear failed ($failedCount)')),
                  const PopupMenuItem(value: 'old', child: Text('Clear older than 30 days')),
                  const PopupMenuItem(value: 'all', child: Text('Clear all')),
                ],
              ),
            ],
          ),
          body: PageBody(
            child: all.isEmpty
                ? Center(child: Text(app.settings.saveHistory ? 'No transfers yet' : 'History is turned off in Settings', style: TextStyle(color: muted)))
                : ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      SoftCard(
                        selected: true,
                        child: Row(children: [
                          const IconBox(icon: Icons.speed_rounded, size: 48, active: true),
                          const SizedBox(width: 14),
                          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('Top speed', style: TextStyle(color: muted)),
                            Text(top > 0 ? fmtSpeed(top) : '-', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 24)),
                          ]),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      Wrap(spacing: 8, runSpacing: 4, children: [
                        for (final f in const [('done', 'Completed'), ('failed', 'Failed'), ('sent', 'Sent'), ('received', 'Received')])
                          FilterChip(
                            label: Text(f.$2),
                            selected: _filters.contains(f.$1),
                            onSelected: (v) => setState(() => v ? _filters.add(f.$1) : _filters.remove(f.$1)),
                          ),
                      ]),
                      const SizedBox(height: 8),
                      if (shown.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Center(child: Text('Nothing matches these filters', style: TextStyle(color: muted)))),
                      for (final e in shown)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: SoftCard(
                            onTap: () => _details(e),
                            child: Row(children: [
                              IconBox(icon: e.incoming ? Icons.south_west_rounded : Icons.north_east_rounded, size: 44, active: e.ok),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  Text('${e.incoming ? 'from' : 'to'} ${e.peer} · ${fmtBytes(e.bytes)} · ${_fmtTime(e.time)}',
                                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: muted, fontSize: 13)),
                                  if (!e.ok && e.failure != null)
                                    Text(e.failure!.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.error, fontSize: 13, fontWeight: FontWeight.w600)),
                                ]),
                              ),
                              if (!e.ok)
                                Icon(e.status == 'cancelled' ? Icons.block_rounded : Icons.error_outline_rounded, color: cs.error)
                              else if (e.speed > 0)
                                Text(fmtSpeed(e.speed), style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700, fontSize: 13)),
                            ]),
                          ),
                        ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
