import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../app_state.dart';
import '../models.dart';
import '../platform/android_bridge.dart';
import '../version.dart';
import 'diagnostics_page.dart';
import 'dialogs.dart';
import 'theme.dart';
import 'update_sheet.dart';

class SettingsTab extends StatelessWidget {
  const SettingsTab({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: PageBody(
          child: ListenableBuilder(
            listenable: app,
            builder: (context, _) => _content(context),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final s = app.settings;
    final primary = Theme.of(context).colorScheme.primary;
    final muted = mutedColor(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [
        const SectionLabel('Preferences'),
        const SizedBox(height: 4),
        Text('Settings', style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 24),

        // ------------------------------------------------ GENERAL
        const _Heading('General'),
        _Group(children: [
          _Row(
            icon: Icons.contrast_rounded,
            title: 'Theme',
            trailing: _Pill(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<ThemeMode>(
                  value: s.themeMode,
                  isDense: true,
                  borderRadius: BorderRadius.circular(16),
                  items: const [
                    DropdownMenuItem(value: ThemeMode.system, child: Text('System')),
                    DropdownMenuItem(value: ThemeMode.light, child: Text('Light')),
                    DropdownMenuItem(value: ThemeMode.dark, child: Text('Dark')),
                  ],
                  onChanged: (v) {
                    if (v != null) s.setTheme(v);
                  },
                ),
              ),
            ),
          ),
          _Row(
            icon: Icons.palette_outlined,
            title: 'Accent color',
            trailing: _Pill(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  value: s.accentIndex.clamp(0, kAccents.length - 1),
                  isDense: true,
                  borderRadius: BorderRadius.circular(16),
                  items: [
                    for (var i = 0; i < kAccents.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Container(width: 12, height: 12, decoration: BoxDecoration(shape: BoxShape.circle, color: kAccents[i].$2)),
                          const SizedBox(width: 8),
                          Text(kAccents[i].$1),
                        ]),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) s.setAccent(v);
                  },
                ),
              ),
            ),
          ),
          _Row(
            icon: Icons.auto_awesome_rounded,
            title: 'Animations',
            subtitle: 'Use smooth transitions',
            trailing: Switch(value: s.animations, onChanged: s.setAnimations),
          ),
        ]),

        // ------------------------------------------------ RECEIVE & STORAGE
        const SizedBox(height: 24),
        const _Heading('Receive & storage'),
        _Group(children: [
          _Row(
            icon: Icons.download_rounded,
            title: 'Quick Save',
            subtitle: 'Accept files automatically',
            trailing: Switch(
              value: s.quickSaveAll,
              onChanged: (v) async {
                if (v) {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Accept everything?'),
                      content: const Text(
                          'Anyone on your Wi-Fi will be able to send files to this device without asking. Turn on "Require PIN" to stay safe on shared networks.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Turn on')),
                      ],
                    ),
                  );
                  if (ok != true) return;
                }
                await s.setQuickSaveAll(v);
              },
            ),
          ),
          _Row(
            icon: Icons.favorite_border_rounded,
            title: 'Quick Save for Favorites',
            subtitle: 'Always accept from favorites',
            trailing: Switch(value: s.quickSaveFavorites, onChanged: s.setQuickSaveFavorites),
          ),
          _Row(
            icon: Icons.lock_outline_rounded,
            title: 'Require PIN',
            subtitle: 'Senders must enter your PIN',
            trailing: Switch(
              value: s.hasPin,
              onChanged: (v) async {
                if (!v) {
                  await s.setPin(null);
                  return;
                }
                final pin = await textPrompt(context,
                    title: 'Set PIN (6-8 digits)', obscure: true, keyboard: TextInputType.number, okLabel: 'Save');
                if (pin == null) return;
                if (RegExp(r'^\d{6,8}$').hasMatch(pin)) {
                  await s.setPin(pin);
                } else {
                  app.toast('PIN must be 6 to 8 digits');
                }
              },
            ),
          ),
          FutureBuilder<String>(
            future: app.saveDir(),
            builder: (_, snap) => _Row(
              icon: Icons.folder_outlined,
              title: 'Save to folder',
              subtitle: snap.data ?? '...',
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (s.saveDir != null) TextButton(onPressed: () => s.setSaveDir(null), child: const Text('Reset')),
                FilledButton.tonal(
                  onPressed: () async {
                    final d = await FilePicker.platform.getDirectoryPath();
                    if (d != null) await s.setSaveDir(d);
                  },
                  child: const Text('Change'),
                ),
              ]),
            ),
          ),
          if (Platform.isAndroid)
            _Row(
              icon: Icons.sd_storage_outlined,
              title: 'All files access',
              subtitle: 'Needed to save into Downloads',
              onTap: () => Permission.manageExternalStorage.request(),
              trailing: Icon(Icons.chevron_right_rounded, color: muted),
            ),
          _Row(
            icon: Icons.check_rounded,
            title: 'Auto Finish',
            subtitle: 'Close completed transfers',
            trailing: Switch(value: s.autoFinish, onChanged: s.setAutoFinish),
          ),
          _Row(
            icon: Icons.history_rounded,
            title: 'Save to history',
            trailing: Switch(value: s.saveHistory, onChanged: s.setSaveHistory),
          ),
        ]),

        // ------------------------------------------------ NETWORK
        const SizedBox(height: 24),
        const _Heading('Network'),
        _Group(children: [
          _Row(
            icon: Icons.edit_outlined,
            title: 'Device name',
            onTap: () async {
              final v = await textPrompt(context, title: 'Device name', label: s.alias);
              if (v != null && v.isNotEmpty) {
                await s.setAlias(v);
                app.discovery.announce(reply: true); // tell peers about the new name
              }
            },
            trailing: _Pill(child: Text(s.alias)),
          ),
          const _Row(icon: Icons.wifi_rounded, title: 'Port', subtitle: '$kPort · Automatic'),
        ]),

        // ------------------------------------------------ TRANSFERS
        const SizedBox(height: 24),
        const _Heading('Transfers'),
        _Group(children: [
          _Row(
            icon: Icons.layers_outlined,
            title: 'Transfers at once',
            subtitle: 'Extra transfers wait in the queue',
            trailing: _Pill(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  value: s.maxJobs,
                  isDense: true,
                  borderRadius: BorderRadius.circular(16),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('1')),
                    DropdownMenuItem(value: 2, child: Text('2')),
                    DropdownMenuItem(value: 3, child: Text('3')),
                  ],
                  onChanged: (v) {
                    if (v != null) s.setMaxJobs(v);
                  },
                ),
              ),
            ),
          ),
          _Row(
            icon: Icons.file_copy_outlined,
            title: 'Files at once',
            subtitle: 'Parallel files inside one transfer. Lower it for slow disks.',
            trailing: _Pill(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  value: s.maxParallelFiles,
                  isDense: true,
                  borderRadius: BorderRadius.circular(16),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('1')),
                    DropdownMenuItem(value: 2, child: Text('2')),
                    DropdownMenuItem(value: 3, child: Text('3')),
                    DropdownMenuItem(value: 4, child: Text('4')),
                  ],
                  onChanged: (v) {
                    if (v != null) s.setMaxParallelFiles(v);
                  },
                ),
              ),
            ),
          ),
          if (Platform.isAndroid)
            FutureBuilder<bool>(
              future: AndroidBridge.isIgnoringBatteryOptimizations(),
              builder: (_, snap) {
                final ok = snap.data ?? true;
                return _Row(
                  icon: Icons.battery_charging_full_rounded,
                  title: 'Keep transfers alive',
                  subtitle: ok
                      ? 'Battery: unrestricted. Long transfers keep running.'
                      : 'Battery optimization may pause long transfers. Tap to fix.',
                  trailing: Icon(ok ? Icons.check_circle_rounded : Icons.warning_amber_rounded, color: ok ? primary : Colors.orange),
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Keep big transfers running'),
                      content: const SingleChildScrollView(
                        child: Text(
                          'KAY Drop shows a notification and keeps Wi-Fi awake while files transfer, so locking the screen or switching apps is fine.\n\n'
                          'Some phones (Xiaomi, Huawei, OnePlus, Samsung, Oppo, Vivo) still stop apps in the background. If a long transfer stops:\n\n'
                          '1. Tap "Allow" below.\n'
                          '2. In the phone settings open Apps > KAY Drop > Battery and choose "Unrestricted" (or "No restrictions").\n'
                          '3. Allow notifications for KAY Drop.\n\n'
                          'If it still stops, a retry resumes where it left off.',
                        ),
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
                        FilledButton(
                          onPressed: () {
                            Navigator.pop(c);
                            AndroidBridge.requestIgnoreBatteryOptimizations();
                          },
                          child: const Text('Allow'),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          _Row(
            icon: Icons.network_check_rounded,
            title: 'Connection diagnostics',
            subtitle: "Can't see a device? Find out why",
            trailing: Icon(Icons.chevron_right_rounded, color: muted),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DiagnosticsPage(app: app))),
          ),
        ]),

        // ------------------------------------------------ UPDATES
        const SizedBox(height: 24),
        const _Heading('Updates'),
        _Group(children: [
          _Row(
            icon: Icons.system_update_alt_rounded,
            title: 'Check for updates',
            subtitle: 'Installed: v$kAppVersion (build $kBuildNumber)',
            trailing: Icon(Icons.chevron_right_rounded, color: muted),
            onTap: () => showUpdateFlow(context, app),
          ),
          _Row(
            icon: Icons.cloud_sync_outlined,
            title: 'Check when the app starts',
            subtitle: 'Off by default. KAY Drop only goes online when you ask.',
            trailing: Switch(value: s.checkUpdatesOnStart, onChanged: s.setCheckUpdatesOnStart),
          ),
          if (kSponsorUrl.isNotEmpty)
            _Row(
              icon: Icons.favorite_border_rounded,
              title: 'Support KAY Drop',
              subtitle: 'Optional. Transfers stay free, unthrottled and ad-free.',
              trailing: Icon(Icons.open_in_new_rounded, color: muted),
              onTap: () => AndroidBridge.openUrl(kSponsorUrl),
            ),
        ]),

        // ------------------------------------------------ ABOUT
        const SizedBox(height: 24),
        const _Heading('About'),
        _Group(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(children: [
              const KayLogo(size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('KAY Drop', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                  Text('Version $kAppVersion (build $kBuildNumber)', style: TextStyle(color: muted)),
                ]),
              ),
            ]),
          ),
          _Row(
            icon: Icons.inventory_2_outlined,
            title: 'Free & open source',
            subtitle: 'MIT License',
            trailing: Icon(Icons.chevron_right_rounded, color: muted),
            onTap: () => showDialog<void>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('MIT License'),
                content: const Text('KAY Drop is free and open-source software released under the MIT License. No ads, no tracking, no accounts, and it works without internet.'),
                actions: [
                  TextButton(
                    onPressed: () => showLicensePage(context: c, applicationName: 'KAY Drop', applicationVersion: kAppVersion),
                    child: const Text('Third-party licenses'),
                  ),
                  TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
                ],
              ),
            ),
          ),
          _Row(
            icon: Icons.info_outline_rounded,
            title: 'Help & information',
            subtitle: 'Privacy, licenses and support',
            trailing: Icon(Icons.chevron_right_rounded, color: muted),
            onTap: () => showDialog<void>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text("Can't see a device?"),
                content: const SingleChildScrollView(
                  child: Text(
                    '1. Both devices must be on the same Wi-Fi.\n\n'
                    '2. On Windows set the network to "Private" and allow KAY Drop in the firewall (TCP and UDP port 53317).\n\n'
                    '3. Some routers block devices from seeing each other ("AP/client isolation") and guest networks often do. Try a phone hotspot.\n\n'
                    '4. Turn off VPNs, then press refresh on the Send tab.\n\n'
                    '5. Use "Add by IP" on the Send tab with the address shown on the other device.\n\n'
                    'Privacy: transfers are encrypted (TLS) and go directly between your devices. Nothing is sent to the internet.',
                  ),
                ),
                actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
              ),
            ),
          ),
        ]),
        const SizedBox(height: 24),
        Center(child: Text('Local sharing, made private.', style: TextStyle(color: muted))),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(left: 4, bottom: 10), child: SectionLabel(text));
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => SoftCard(
        padding: EdgeInsets.zero,
        child: Column(children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(indent: 16, endIndent: 16),
            children[i],
          ],
        ]),
      );
}

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.title, this.subtitle, this.trailing, this.onTap});
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(children: [
            IconBox(icon: icon, size: 44),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17)),
                if (subtitle != null)
                  Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: mutedColor(context), fontSize: 14)),
              ]),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ]),
        ),
      );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: lineColor(context)),
          color: isDark(context) ? const Color(0x0DFFFFFF) : const Color(0x08000000),
        ),
        child: child,
      );
}
