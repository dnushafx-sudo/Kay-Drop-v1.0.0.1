import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models.dart';
import '../platform/android_bridge.dart';
import '../version.dart';
import 'theme.dart';

class _Check {
  _Check(this.title, this.ok, this.detail); // ok: true / false / null (= just information)
  final String title;
  final bool? ok;
  final String detail;
}

/// "Why can't I see my other device?" Checks the usual suspects and says what to do.
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key, required this.app});
  final AppState app;
  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  AppState get app => widget.app;
  List<_Check> _checks = [];
  bool _running = true;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<String?> _ps(String command) async {
    try {
      final r = await Process.run('powershell.exe', ['-NoProfile', '-Command', command]).timeout(const Duration(seconds: 8));
      return (r.stdout as String).trim();
    } catch (_) {
      return null;
    }
  }

  Future<void> _run() async {
    setState(() => _running = true);
    final c = <_Check>[];
    final ips = app.ips;
    c.add(_Check('Network address', ips.isNotEmpty,
        ips.isEmpty ? 'No local IPv4 address. Connect to Wi-Fi (or turn on a hotspot).' : ips.join(', ')));
    if (ips.length > 1) {
      c.add(_Check('Several networks', null,
          'This device has ${ips.length} addresses (VPN, virtual or second adapter?). Discovery may use the wrong one. Turn off VPNs you do not need.'));
    }
    c.add(_Check('Receiver', app.serverOnline,
        app.serverOnline ? 'Listening on port $kPort.' : (app.error ?? 'Not running. Another copy of KAY Drop may already be using port $kPort.')));
    c.add(_Check('Multicast discovery', app.discovery.multicastOk,
        app.discovery.multicastOk ? 'Socket bound. Announcing every 5 seconds.' : (app.discoveryError ?? 'Not available. The subnet scan still works but is slower.')));
    final viaMulticast = app.peers.values.where((d) => !d.viaScan).length;
    final viaScan = app.peers.values.where((d) => d.viaScan).length;
    c.add(_Check('Devices found', app.peers.isNotEmpty,
        '${app.peers.length} found ($viaMulticast by broadcast, $viaScan by scan).${app.peers.isEmpty ? ' Open KAY Drop on the other device, on the same Wi-Fi.' : ''}'));
    if (app.peers.isNotEmpty && viaMulticast == 0) {
      c.add(_Check('Broadcast blocked?', false,
          'Devices were only found by scanning, not by broadcast. The router may block multicast. Everything still works, but new devices appear more slowly.'));
    }
    final subnets = {for (final ip in ips) ip.split('.').take(3).join('.')};
    final foreign = app.peers.values.where((d) => !subnets.contains(d.ip.split('.').take(3).join('.'))).length;
    if (foreign > 0) {
      c.add(_Check('Different subnet', false, '$foreign device(s) are on another subnet. Connect both devices to the same Wi-Fi / router.'));
    }

    if (Platform.isWindows) {
      final cat = await _ps('(Get-NetConnectionProfile | Select-Object -First 1).NetworkCategory');
      if (cat != null && cat.isNotEmpty) {
        final isPublic = cat.toLowerCase().contains('public');
        c.add(_Check('Windows network profile', !isPublic,
            isPublic ? 'The network is set to "Public": Windows blocks discovery. Settings > Network & internet > Wi-Fi > your network > Private.' : 'Network profile: $cat.'));
      }
      try {
        final r = await Process.run('netsh', ['advfirewall', 'firewall', 'show', 'rule', 'name=KAY Drop (TCP $kPort)']).timeout(const Duration(seconds: 8));
        final exists = r.exitCode == 0;
        c.add(_Check('Firewall rule', exists ? true : null,
            exists ? 'The KAY Drop firewall rule exists.' : 'No explicit rule found. If devices cannot reach this PC, allow KAY Drop on Private networks when Windows asks, or run scripts\\windows-firewall.ps1 as administrator.'));
      } catch (_) {}
    }
    if (Platform.isAndroid) {
      final ok = await AndroidBridge.isIgnoringBatteryOptimizations();
      c.add(_Check('Battery optimization', ok, ok ? 'Unrestricted: long transfers keep running.' : 'Restricted: Android may pause long transfers. Settings > Battery optimization.'));
    }
    if (!mounted) return;
    setState(() {
      _checks = c;
      _running = false;
    });
  }

  String _report() {
    final b = StringBuffer('KAY Drop $kAppVersion (build $kBuildNumber) on ${Platform.operatingSystem}\n');
    for (final c in _checks) {
      b.writeln('[${c.ok == null ? 'info' : (c.ok! ? 'ok' : 'PROBLEM')}] ${c.title}: ${c.detail}');
    }
    return b.toString();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Connection diagnostics'), actions: [
        IconButton(
          tooltip: 'Copy report',
          icon: const Icon(Icons.copy_rounded),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: _report()));
            app.toast('Report copied');
          },
        ),
      ]),
      body: PageBody(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          if (_running) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          for (final c in _checks)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SoftCard(
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(
                    c.ok == null ? Icons.info_outline_rounded : (c.ok! ? Icons.check_circle_rounded : Icons.error_rounded),
                    color: c.ok == null ? mutedColor(context) : (c.ok! ? cs.primary : cs.error),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(c.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                      Text(c.detail, style: TextStyle(color: mutedColor(context))),
                    ]),
                  ),
                ]),
              ),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: () async {
              await app.refresh();
              await _run();
            },
            icon: const Icon(Icons.radar_rounded),
            label: const Text('Re-scan network and re-check'),
          ),
          const SizedBox(height: 12),
          Text(
            'Still stuck? Use "Add by IP" on the Send tab with the address shown on the other device. Some routers block devices from talking to each other (AP/client isolation); a phone hotspot always works.',
            style: TextStyle(color: mutedColor(context)),
          ),
        ]),
      ),
    );
  }
}
