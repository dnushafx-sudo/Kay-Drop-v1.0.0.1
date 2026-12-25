import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models.dart';
import '../transfer/failures.dart';
import '../util.dart';
import '../version.dart';
import 'history_page.dart';
import 'theme.dart';

/// Home screen: this device, live transfers (queued / running / paused / failed) and received text.
class ReceiveTab extends StatefulWidget {
  const ReceiveTab({super.key, required this.app});
  final AppState app;
  @override
  State<ReceiveTab> createState() => _ReceiveTabState();
}

class _ReceiveTabState extends State<ReceiveTab> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(seconds: 3));

  AppState get app => widget.app;

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _syncAnimation(bool on) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (on && !_pulse.isAnimating) _pulse.repeat();
      if (!on && _pulse.isAnimating) _pulse.stop();
    });
  }

  void _about(BuildContext context) {
    final fp = app.cert.fingerprint;
    final shown = '${fp.substring(0, 16)}\n${fp.substring(16, 32)}';
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('KAY Drop'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Version $kAppVersion (build $kBuildNumber) · MIT License'),
            const SizedBox(height: 8),
            Text('This device: ${app.settings.alias}'),
            const SizedBox(height: 12),
            const Text('Security fingerprint', style: TextStyle(fontWeight: FontWeight.bold)),
            SelectableText(shown, style: const TextStyle(fontFamily: 'monospace')),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final muted = mutedColor(context);
    return Scaffold(
      body: SafeArea(
        child: PageBody(
          child: ListenableBuilder(
            listenable: app,
            builder: (context, _) {
              final online = app.serverOnline && app.ips.isNotEmpty;
              _syncAnimation(app.settings.animations && online);
              return ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                children: [
                  Row(children: [
                    const Spacer(),
                    IconButton(
                      tooltip: 'History',
                      icon: const Icon(Icons.history_rounded),
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HistoryPage(app: app))),
                    ),
                    IconButton(tooltip: 'About', icon: const Icon(Icons.info_outline_rounded), onPressed: () => _about(context)),
                  ]),
                  const SizedBox(height: 8),
                  Center(
                    child: SizedBox(
                      width: 270,
                      height: 270,
                      child: Stack(alignment: Alignment.center, children: [
                        Positioned.fill(
                          child: AnimatedBuilder(
                            animation: _pulse,
                            builder: (_, __) => CustomPaint(painter: _RadarPainter(_pulse.value, primary, online)),
                          ),
                        ),
                        const KayLogo(size: 130),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Center(child: SectionLabel('This device')),
                  const SizedBox(height: 6),
                  Center(
                    child: Text(app.settings.alias,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
                  ),
                  if (app.error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(app.error!, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  if (app.transfers.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    const SectionLabel('Transfers'),
                    const SizedBox(height: 10),
                    for (final t in app.transfers) _TransferTile(app, t),
                  ],
                  if (app.texts.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const SectionLabel('Received text'),
                    const SizedBox(height: 10),
                    for (final t in app.texts.take(20))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: SoftCard(
                          child: Row(children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                SelectableText(t.text, maxLines: 8),
                                const SizedBox(height: 4),
                                Text('from ${t.from}', style: TextStyle(color: muted, fontSize: 13)),
                              ]),
                            ),
                            IconButton(
                              tooltip: 'Copy',
                              icon: const Icon(Icons.copy_rounded),
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: t.text));
                                app.toast('Copied');
                              },
                            ),
                          ]),
                        ),
                      ),
                  ],
                  const SizedBox(height: 20),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.verified_user_outlined, size: 18, color: muted),
                    const SizedBox(width: 8),
                    Text('Files stay on your local network', style: TextStyle(color: muted)),
                  ]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(this.t, this.color, this.active);
  final double t;
  final Color color;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final maxR = size.width / 2;
    canvas.drawCircle(
      c,
      maxR * 0.6,
      Paint()..shader = RadialGradient(colors: [color.withAlpha(45), color.withAlpha(0)]).createShader(Rect.fromCircle(center: c, radius: maxR * 0.6)),
    );
    for (var i = 0; i < 3; i++) {
      final p = active ? ((t + i / 3) % 1.0) : (0.2 + i * 0.3);
      final r = maxR * (0.45 + 0.55 * p);
      final a = active ? (1 - p) * 0.4 : 0.12;
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color.withAlpha((a * 255).round().clamp(0, 255)),
      );
    }
  }

  @override
  bool shouldRepaint(_RadarPainter old) => old.t != t || old.color != color || old.active != active;
}

class _TransferTile extends StatelessWidget {
  const _TransferTile(this.app, this.t);
  final AppState app;
  final TransferItem t;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final primary = cs.primary;
    final muted = mutedColor(context);
    final live = t.isLive;
    final queued = t.status == TransferStatus.queued;

    final String status = switch (t.status) {
      TransferStatus.queued => 'Queued',
      TransferStatus.waiting => t.incoming ? 'Starting...' : 'Waiting for the other device...',
      TransferStatus.active => '${fmtBytes(t.done)} / ${fmtBytes(t.total)}',
      TransferStatus.paused => 'Paused · ${fmtBytes(t.done)} / ${fmtBytes(t.total)}',
      TransferStatus.verifying => 'Verifying the file...',
      TransferStatus.done => 'Done · ${fmtBytes(t.total)}${t.peakSpeed > 0 ? ' · avg ${fmtSpeed(t.avgSpeed)}' : ''}',
      TransferStatus.failed => t.failure?.title ?? 'Failed',
      TransferStatus.cancelled => 'Cancelled',
    };
    final direction = t.incoming ? 'from' : 'to';
    final failed = t.status == TransferStatus.failed;
    final eta = t.eta;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SoftCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            IconBox(icon: t.incoming ? Icons.south_west_rounded : Icons.north_east_rounded, size: 44, active: !failed),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                Text('$direction ${t.peer} · $status', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: failed ? cs.error : muted, fontSize: 13)),
              ]),
            ),
            if (live || queued) ...[
              if (!t.incoming && live)
                IconButton(
                  tooltip: t.paused ? 'Resume' : 'Pause',
                  icon: Icon(t.paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                  onPressed: () => t.paused ? app.resumeTransfer(t) : app.pauseTransfer(t),
                ),
              IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close_rounded), onPressed: () => app.cancelTransfer(t)),
            ] else if (t.status == TransferStatus.done)
              Icon(Icons.check_circle_rounded, color: primary)
            else if (failed)
              Icon(Icons.error_outline_rounded, color: cs.error),
          ]),
          if (t.note != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(t.note!, style: TextStyle(color: primary, fontSize: 13))),
          if (live) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: (t.status == TransferStatus.waiting || t.status == TransferStatus.verifying) ? null : t.progress,
                minHeight: 6,
              ),
            ),
          ],
          if (t.status == TransferStatus.active && t.speed > 0) ...[
            const SizedBox(height: 8),
            Text(
              '${fmtSpeed(t.speed)}${eta != null ? '   ·   ${fmtDuration(eta)} left' : ''}   ·   top ${fmtSpeed(t.peakSpeed)}',
              style: TextStyle(color: primary, fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ],
          if (failed && t.failure != null) ...[
            const SizedBox(height: 8),
            if ((t.failure!.detail ?? '').isNotEmpty) Text(t.failure!.detail!, style: TextStyle(color: cs.error, fontSize: 13)),
            Text(t.failure!.hint, style: TextStyle(color: muted, fontSize: 13)),
            if (!t.incoming && t.retryFiles.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => app.retryTransfer(t),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(t.done > 0 ? 'Retry (resumes)' : 'Retry'),
                ),
              ),
          ],
        ]),
      ),
    );
  }
}
