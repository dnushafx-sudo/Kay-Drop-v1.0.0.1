import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models.dart';
import '../util.dart';

/// Finds other KAY Drop devices without internet:
///
///  1. UDP multicast (224.0.0.167:53317) plus directed broadcast on every local /24: every device
///     announces itself every 5 s and listens. A newly started device (or a network change) sends
///     `announce: true`, which makes everyone answer with a unicast reply.
///  2. Fallback: HTTPS probe of every address in the local /24 subnet. This still works on
///     networks / phones where multicast is filtered.
///  3. Network watcher (in AppState) calls [onNetworkChanged] when the Wi-Fi changes, so the
///     list recovers in a few seconds instead of waiting for the next timer.
class DiscoveryService {
  DiscoveryService(this.app);
  final AppState app;

  // Android drops multicast packets unless a WifiManager.MulticastLock is held.
  static const _channel = MethodChannel('kaydrop/multicast');

  RawDatagramSocket? _sock;
  Timer? _timer;
  int _tick = 0;
  bool _scanning = false;

  /// True while the multicast socket is bound (used by the diagnostics page).
  bool get multicastOk => _sock != null;

  Future<void> start() async {
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('acquire');
      } catch (_) {}
    }
    try {
      final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, kPort, reuseAddress: true);
      s.broadcastEnabled = true;
      _sock = s;
      app.discoveryError = null;
      await _join();
      s.listen(_onEvent);
      announceBurst();
      _timer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (++_tick % 6 == 0) _join(); // re-join regularly, interfaces come and go
        announce(reply: false);
      });
    } catch (e) {
      app.discoveryError = 'Multicast discovery unavailable ($e). Subnet scan is still active.';
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _sock?.close();
    _sock = null;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('release');
      } catch (_) {}
    }
  }

  Future<void> _join() async {
    final s = _sock;
    if (s == null) return;
    final group = InternetAddress(kMulticastGroup);
    final nics = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    for (final nic in nics) {
      try {
        s.joinMulticast(group, nic);
      } catch (_) {/* already joined, or NIC without multicast */}
    }
  }

  /// Called when the set of local addresses changed (Wi-Fi reconnect, hotspot, VPN ...).
  Future<void> onNetworkChanged() async {
    if (_sock == null) {
      // the socket may have died together with the old network: try to bind again
      await start();
    } else {
      await _join();
      announceBurst();
    }
    unawaited(scanSubnets());
  }

  /// Several quick announcements: neighbours that just woke up still hear us within seconds.
  void announceBurst() {
    announce(reply: true);
    for (final ms in [500, 1500, 3500]) {
      Timer(Duration(milliseconds: ms), () => announce(reply: true));
    }
  }

  /// [reply] = true asks receivers to answer with a unicast announcement.
  void announce({required bool reply}) {
    final s = _sock;
    if (s == null) return;
    final data = utf8.encode(jsonEncode({...app.me.toJson(), 'announce': reply}));
    final targets = <String>[kMulticastGroup, '255.255.255.255'];
    for (final ip in app.ips) {
      final o = ip.split('.');
      if (o.length == 4) targets.add('${o[0]}.${o[1]}.${o[2]}.255'); // directed broadcast of that /24
    }
    for (final t in targets) {
      try {
        s.send(data, InternetAddress(t), kPort);
      } catch (_) {}
    }
  }

  void _onEvent(RawSocketEvent ev) {
    final s = _sock;
    if (ev != RawSocketEvent.read || s == null) return;
    for (var dg = s.receive(); dg != null; dg = s.receive()) {
      try {
        final j = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
        if (j['protocol'] != kProtocol) continue;
        final d = Device.fromJson(j, ip: dg.address.address);
        if (d.fingerprint == app.cert.fingerprint) continue; // our own packet
        app.upsertPeer(d);
        if (j['announce'] == true) {
          s.send(utf8.encode(jsonEncode({...app.me.toJson(), 'announce': false})), dg.address, kPort);
        }
      } catch (_) {
        // not ours / malformed: ignore
      }
    }
  }

  /// Fallback discovery by probing the local /24 networks.
  Future<void> scanSubnets() async {
    if (_scanning) return;
    _scanning = true;
    app.setScanning(true);
    try {
      app.ips = await localIpv4s();
      final targets = <String>[];
      for (final ip in app.ips) {
        final o = ip.split('.');
        if (o.length != 4) continue;
        final prefix = '${o[0]}.${o[1]}.${o[2]}';
        for (var i = 1; i < 255; i++) {
          final t = '$prefix.$i';
          if (!app.ips.contains(t)) targets.add(t);
        }
      }
      for (var i = 0; i < targets.length; i += 48) {
        await Future.wait(targets.skip(i).take(48).map(_probe));
      }
    } finally {
      _scanning = false;
      app.setScanning(false);
    }
  }

  Future<void> _probe(String ip) async {
    final d = await app.client.fetchInfo(ip);
    if (d != null) app.upsertPeer(d, viaScan: true);
  }
}
