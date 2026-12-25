import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'models.dart';
import 'platform/android_bridge.dart';
import 'services/cert_service.dart';
import 'services/client_service.dart';
import 'services/discovery_service.dart';
import 'services/history_store.dart';
import 'services/migrations.dart';
import 'services/server_service.dart';
import 'services/settings_service.dart';
import 'services/update_service.dart';
import 'transfer/failures.dart';
import 'transfer/file_sender.dart';
import 'transfer/part_store.dart';
import 'ui/dialogs.dart';
import 'util.dart';

class _SendJob {
  _SendJob(this.item, this.target, this.files);
  final TransferItem item;
  final Device target;
  final List<FileMeta> files;
}

/// Lets several workers share one "re-handshake" when the receiver lost the session.
class _PrepHolder {
  _PrepHolder(this.current);
  PrepareResult current;
  Future<PrepareResult>? pending;
}

/// Single source of truth for the UI; wires discovery, server, client, queue and settings together.
class AppState extends ChangeNotifier {
  final settings = Settings();
  final cert = CertService();
  final client = ClientService();
  final updater = UpdateService();
  final navKey = GlobalKey<NavigatorState>();
  final messengerKey = GlobalKey<ScaffoldMessengerState>();
  late final ServerService server;
  late final DiscoveryService discovery;
  late final HistoryStore history;
  late final String dataDir;

  final Map<String, Device> peers = {}; // fingerprint -> device
  final List<TransferItem> transfers = [];
  final List<ReceivedText> texts = [];
  final Map<String, String> _pinCache = {}; // fingerprint -> PIN typed this session
  final List<_SendJob> _jobs = [];
  int _running = 0;
  int _idCounter = 0;

  bool ready = false;
  bool scanning = false;
  bool serverOnline = false;
  String? fatal; // startup failure
  String? error; // server could not start
  String? discoveryError;
  List<String> ips = [];

  Timer? _pruneTimer;
  Timer? _notifyTimer;
  Timer? _netTimer;
  bool _serviceOn = false;
  DateTime _lastServiceUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  bool _askedNotifications = false;

  /// Our identity as announced to others (alias can change at runtime).
  Device get me => Device(
        alias: settings.alias,
        deviceType: (Platform.isAndroid || Platform.isIOS) ? 'mobile' : 'desktop',
        fingerprint: cert.fingerprint,
        platform: Platform.operatingSystem,
      );

  void touch() => notifyListeners();

  Future<void> init() async {
    try {
      await settings.load();
      settings.addListener(notifyListeners);
      final support = await getApplicationSupportDirectory();
      await Directory(support.path).create(recursive: true);
      dataDir = support.path;
      await Migrator.run(settings.prefs, dataDir); // upgrade old data layouts safely
      history = HistoryStore(dataDir);
      history.addListener(notifyListeners);
      await history.load();
      await PartStore.init(dataDir);
      unawaited(PartStore.cleanupStale(const Duration(days: 7)));
      unawaited(updater.cleanupDownloads());
      if (Platform.isAndroid) {
        // delete leftover temporary copies made by the Android file picker (can be GBs)
        try {
          await FilePicker.platform.clearTemporaryFiles();
        } catch (_) {}
      }
      await cert.ensure();
      ips = await localIpv4s();
      server = ServerService(this);
      discovery = DiscoveryService(this);
      try {
        await server.start();
        serverOnline = true;
      } catch (e) {
        error = 'Could not start the receiver on port $kPort (is another copy running?): $e';
      }
      await discovery.start();
      ready = true;
      notifyListeners();
      discovery.scanSubnets();
      _pruneTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        final now = DateTime.now();
        final before = peers.length;
        peers.removeWhere((_, d) => !d.viaScan && now.difference(d.lastSeen) > const Duration(seconds: 20));
        if (peers.length != before) notifyListeners();
      });
      // Recover quickly when the Wi-Fi changes instead of waiting for timers.
      _netTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
        final now = await localIpv4s();
        if (now.join(',') != ips.join(',')) {
          ips = now;
          notifyListeners();
          await discovery.onNetworkChanged();
        }
      });
      if (settings.checkUpdatesOnStart) unawaited(_quietUpdateCheck());
    } catch (e) {
      fatal = 'Startup failed: $e';
      notifyListeners();
    }
  }

  Future<void> _quietUpdateCheck() async {
    try {
      final r = await updater.fetchLatest();
      if (r != null && updater.isNewer(r)) toast('Update ${r.label} is available: Settings > Updates');
    } catch (_) {}
  }

  /// Start/stop receiving and being visible to others.
  Future<void> setServerRunning(bool on) async {
    if (on) {
      try {
        await server.start();
        error = null;
        serverOnline = true;
      } catch (e) {
        error = 'Could not start the receiver on port $kPort: $e';
        serverOnline = false;
      }
      await discovery.start();
      notifyListeners();
      discovery.scanSubnets();
    } else {
      await server.stop();
      await discovery.stop();
      serverOnline = false;
      peers.clear();
      notifyListeners();
    }
  }

  // ------------------------------------------------------------ peers
  void upsertPeer(Device d, {bool viaScan = false}) {
    if (d.fingerprint == cert.fingerprint) return;
    if (peers.length >= 200 && !peers.containsKey(d.fingerprint)) return; // flood protection
    final old = peers[d.fingerprint];
    d.viaScan = viaScan;
    d.lastSeen = DateTime.now();
    peers[d.fingerprint] = d;
    if (old == null || old.ip != d.ip || old.alias != d.alias) notifyListeners();
  }

  void setScanning(bool v) {
    scanning = v;
    notifyListeners();
  }

  Future<void> refresh() async {
    peers.removeWhere((_, d) => d.viaScan);
    notifyListeners();
    discovery.announceBurst();
    await discovery.scanSubnets();
  }

  /// Quick Save rules: "all" accepts everyone; "favorites" accepts starred devices, verified by
  /// calling the sender's address back: the device there must present the favorite's certificate.
  Future<bool> isTrusted(Device sender) async {
    if (settings.quickSaveAll) return true;
    if (!settings.quickSaveFavorites || !settings.trusted.containsKey(sender.fingerprint)) return false;
    final probe = await client.fetchInfo(sender.ip, timeout: const Duration(seconds: 2));
    return probe != null && probe.fingerprint == sender.fingerprint;
  }

  // ------------------------------------------------------------ incoming
  Future<bool> askIncoming(IncomingRequest r) async {
    final ctx = navKey.currentContext;
    if (ctx == null) return false;
    final res = await showIncomingDialog(ctx, r);
    if (res.$1 && res.$2) await settings.trust(r.sender.fingerprint, r.sender.alias);
    return res.$1;
  }

  void receiveText(Device from, String text) {
    texts.insert(0, ReceivedText(from.alias, text, DateTime.now()));
    toast('Text received from ${from.alias}');
    notifyListeners();
  }

  /// Folder where received files are stored.
  Future<String> saveDir() async {
    final custom = settings.saveDir;
    if (custom != null && custom.isNotEmpty) return custom;
    if (Platform.isAndroid) {
      if (await Permission.manageExternalStorage.isGranted) return '/storage/emulated/0/Download/KAY Drop';
      final ext = await getExternalStorageDirectory(); // app-private, needs no permission
      return ext?.path ?? (await getApplicationDocumentsDirectory()).path;
    }
    final dl = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    return p.join(dl.path, 'KAY Drop');
  }

  // ------------------------------------------------------------ transfer list
  TransferItem startTransfer({
    required String title,
    required String peer,
    required bool incoming,
    required int total,
    bool isText = false,
    String? peerFingerprint,
    List<RetryFile> retryFiles = const [],
  }) {
    final t = TransferItem(
      id: 't${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}',
      title: title,
      peer: peer,
      incoming: incoming,
      total: total,
      isText: isText,
      peerFingerprint: peerFingerprint,
      retryFiles: retryFiles,
    );
    transfers.insert(0, t);
    if (transfers.length > 60) {
      final i = transfers.lastIndexWhere((x) => x.isFinished);
      if (i >= 0) transfers.removeAt(i);
    }
    _maybeAskNotifications();
    notifyListeners();
    return t;
  }

  void progress(TransferItem t, int bytes) {
    t.addBytes(bytes);
    if (_notifyTimer?.isActive ?? false) return; // throttle UI rebuilds
    _notifyTimer = Timer(const Duration(milliseconds: 200), () {
      _syncService();
      notifyListeners();
    });
  }

  void finish(TransferItem t, {TransferFailure? failure}) {
    if (t.isFinished) return;
    t.failure = failure;
    t.finishedAt = DateTime.now();
    t.note = null;
    t.paused = false;
    t.status = failure == null
        ? TransferStatus.done
        : (failure.kind == FailKind.cancelled ? TransferStatus.cancelled : TransferStatus.failed);
    if (!t.isText && t.peakSpeed == 0 && t.done > 0) t.peakSpeed = t.avgSpeed; // very short transfer
    if (settings.saveHistory) {
      history.add(HistoryEntry(
        id: t.id,
        title: t.title,
        peer: t.peer,
        incoming: t.incoming,
        bytes: t.total,
        doneBytes: t.done,
        time: DateTime.now(),
        status: t.status == TransferStatus.done ? 'done' : (t.status == TransferStatus.cancelled ? 'cancelled' : 'failed'),
        speed: t.isText ? 0 : t.avgSpeed,
        peak: t.isText ? 0 : t.peakSpeed,
        failure: failure,
        peerFingerprint: t.peerFingerprint,
        files: t.incoming ? const [] : t.retryFiles.take(1000).toList(),
      ));
    }
    if (settings.autoFinish && (t.status == TransferStatus.done || t.status == TransferStatus.cancelled)) {
      Timer(const Duration(seconds: 6), () {
        transfers.remove(t);
        notifyListeners();
      });
    }
    _syncService();
    notifyListeners();
  }

  // ------------------------------------------------------------ Android foreground service
  void _maybeAskNotifications() {
    if (!Platform.isAndroid || _askedNotifications) return;
    _askedNotifications = true;
    unawaited(Permission.notification.request()); // lets the "transfer running" notification show
  }

  /// While anything transfers, an Android foreground service (+ wake lock + Wi-Fi lock) keeps the
  /// process and the network alive when the screen locks or the user switches apps.
  void _syncService() {
    if (!Platform.isAndroid) return;
    final live = transfers.where((t) => t.isLive).toList();
    if (live.isEmpty) {
      if (_serviceOn) {
        _serviceOn = false;
        AndroidBridge.stopService();
      }
      return;
    }
    final first = live.first;
    final text = live.length == 1
        ? '${first.incoming ? 'Receiving' : 'Sending'} ${first.title}${first.speed > 0 ? ' · ${fmtSpeed(first.speed)}' : ''}'
        : '${live.length} transfers running';
    final now = DateTime.now();
    if (!_serviceOn) {
      _serviceOn = true;
      _lastServiceUpdate = now;
      AndroidBridge.startService(text);
    } else if (now.difference(_lastServiceUpdate) > const Duration(seconds: 3)) {
      _lastServiceUpdate = now;
      AndroidBridge.updateService(text);
    }
  }

  // ------------------------------------------------------------ queue + sending
  /// Adds a send job to the queue. At most `settings.maxJobs` jobs run at once.
  void enqueueFiles(Device target, List<FileMeta> files) {
    final t = startTransfer(
      title: files.length == 1 ? files.first.fileName : '${files.length} files',
      peer: target.alias,
      incoming: false,
      total: files.fold(0, (a, f) => a + f.size),
      peerFingerprint: target.fingerprint,
      retryFiles: [for (final f in files) RetryFile(f.localPath ?? '', f.relativePath, f.size)],
    );
    t.status = TransferStatus.queued;
    _jobs.add(_SendJob(t, target, files));
    _pump();
  }

  Future<void> sendFiles(Device target, List<FileMeta> files) async => enqueueFiles(target, files);

  void _pump() {
    while (_running < settings.maxJobs) {
      final i = _jobs.indexWhere((j) => j.item.status == TransferStatus.queued && !j.item.cancelled);
      if (i < 0) break;
      final job = _jobs.removeAt(i);
      _running++;
      unawaited(_runSendJob(job));
    }
    notifyListeners();
  }

  Future<void> _runSendJob(_SendJob job) async {
    final t = job.item;
    final target = job.target;
    final files = job.files;
    HttpClient? http;
    try {
      t.status = TransferStatus.waiting;
      notifyListeners();
      final prep = await _withPin(target, (pin) => client.prepare(target, me, files: files, pin: pin));
      if (t.cancelled) {
        unawaited(client.cancelSession(target, prep));
        throw TransferException(const TransferFailure(FailKind.cancelled));
      }
      final holder = _PrepHolder(prep);
      t.markStarted();
      _syncService();
      notifyListeners();

      final c = client.openClient(target);
      http = c;
      t.onCancel = () {
        c.close(force: true);
        unawaited(client.cancelSession(target, holder.current));
      };

      // The receiver lost the session (restart / timeout): ONE shared re-handshake for all workers.
      Future<FileGrant> refreshGrant(FileMeta f, String staleSessionId) async {
        if (holder.current.sessionId != staleSessionId) {
          final g = holder.current.grants[f.id];
          if (g != null) return g;
        }
        var pending = holder.pending;
        if (pending == null) {
          pending = _withPin(target, (pin) => client.prepare(target, me, files: files, pin: pin)).then((r) {
            holder.current = r;
            return r;
          });
          holder.pending = pending;
          unawaited(pending.then<void>((_) => holder.pending = null, onError: (Object _) => holder.pending = null));
        }
        final fresh = await pending;
        final g = fresh.grants[f.id];
        if (g == null) {
          throw TransferException(TransferFailure(FailKind.protocol, 'The receiver did not return ${f.fileName}'));
        }
        return g;
      }

      var next = 0;
      TransferFailure? failure;
      Future<void> worker() async {
        while (failure == null && !t.cancelled) {
          final i = next++;
          if (i >= files.length) return;
          final f = files[i];
          try {
            final grant = holder.current.grants[f.id];
            if (grant == null) {
              throw TransferException(TransferFailure(FailKind.protocol, 'The receiver did not accept ${f.fileName}'));
            }
            await FileSender(
              http: c,
              target: target,
              item: t,
              onBytes: (n) => progress(t, n),
              onResumed: (n) {
                t.adjust(n);
                notifyListeners();
              },
              onChanged: notifyListeners,
              refresh: (stale) => refreshGrant(f, stale),
            ).send(f, grant);
          } catch (e) {
            failure ??= classifyError(e);
          }
        }
      }

      await Future.wait(List.generate(min(settings.maxParallelFiles, files.length), (_) => worker()));
      if (t.cancelled) failure = const TransferFailure(FailKind.cancelled);
      finish(t, failure: failure);
    } catch (e) {
      finish(t, failure: t.cancelled ? const TransferFailure(FailKind.cancelled) : classifyError(e));
    } finally {
      http?.close(force: true);
      _running--;
      _pump();
    }
  }

  Future<void> sendText(Device target, String text) async {
    final t = startTransfer(
      title: text.length > 40 ? '${text.substring(0, 40)}...' : text,
      peer: target.alias,
      incoming: false,
      total: utf8.encode(text).length,
      isText: true,
      peerFingerprint: target.fingerprint,
    );
    t.status = TransferStatus.waiting;
    try {
      await _withPin(target, (pin) => client.prepare(target, me, text: text, pin: pin));
      t.done = t.total;
      finish(t);
    } catch (e) {
      finish(t, failure: classifyError(e));
    }
  }

  // ------------------------------------------------------------ controls
  void pauseTransfer(TransferItem t) {
    if (t.incoming || !t.isLive) return;
    t.pause();
    _syncService();
    notifyListeners();
  }

  void resumeTransfer(TransferItem t) {
    t.resume();
    notifyListeners();
  }

  void cancelTransfer(TransferItem t) {
    if (t.isFinished) return;
    if (t.status == TransferStatus.queued) {
      t.cancelled = true;
      _jobs.removeWhere((j) => j.item == t);
      finish(t, failure: const TransferFailure(FailKind.cancelled));
      return;
    }
    t.cancel(); // incoming: the server hook finishes it; outgoing: the job notices and finishes it
    notifyListeners();
  }

  /// Sends the same files again. The receiver keeps verified blocks, so this resumes.
  Future<bool> retrySend({required String? peerFp, required String peerAlias, required List<RetryFile> files}) async {
    final dev = peerFp == null ? null : peers[peerFp];
    if (dev == null) {
      toast('$peerAlias is not visible right now. Open KAY Drop on it and try again.');
      return false;
    }
    final metas = <FileMeta>[];
    var n = 0;
    for (final f in files) {
      final file = File(f.path);
      if (f.path.isEmpty || !file.existsSync()) {
        toast('File not found: ${p.basename(f.path)}');
        return false;
      }
      metas.add(FileMeta(
        id: '${n++}',
        fileName: p.basename(f.path),
        size: await file.length(),
        relativePath: f.relativePath,
        localPath: f.path,
      ));
    }
    enqueueFiles(dev, metas);
    return true;
  }

  Future<void> retryTransfer(TransferItem t) async {
    if (t.incoming || t.retryFiles.isEmpty) return;
    if (await retrySend(peerFp: t.peerFingerprint, peerAlias: t.peer, files: t.retryFiles)) {
      transfers.remove(t);
      notifyListeners();
    }
  }

  Future<bool> retryFromHistory(HistoryEntry e) =>
      retrySend(peerFp: e.peerFingerprint, peerAlias: e.peer, files: e.files);

  /// Runs [call]; if the receiver demands a PIN, asks the user and retries.
  Future<T> _withPin<T>(Device target, Future<T> Function(String? pin) call) async {
    String? pin = _pinCache[target.fingerprint];
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        return await call(pin);
      } on TransferException catch (e) {
        if (!e.pinProblem) rethrow;
        final ctx = navKey.currentContext;
        if (ctx == null) rethrow;
        pin = await promptPin(ctx, target.alias, wrong: e.pinWrong);
        if (pin == null) throw TransferException(const TransferFailure(FailKind.cancelled));
        _pinCache[target.fingerprint] = pin;
      }
    }
    throw TransferException(const TransferFailure(FailKind.tooManyAttempts));
  }

  void toast(String msg) =>
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));

  @override
  void dispose() {
    _pruneTimer?.cancel();
    _notifyTimer?.cancel();
    _netTimer?.cancel();
    super.dispose();
  }
}
