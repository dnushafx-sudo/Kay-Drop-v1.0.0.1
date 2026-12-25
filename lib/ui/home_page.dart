import 'package:flutter/material.dart';

import '../app_state.dart';
import 'receive_tab.dart';
import 'send_tab.dart';
import 'settings_tab.dart';
import 'theme.dart';

/// Adaptive shell: navigation rail on desktop / wide windows, bottom bar on phones.
/// Tabs: Receive, Send, Settings.
class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.app});
  final AppState app;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _i = 0; // start on Receive

  static const _items = [
    (Icons.download_outlined, Icons.download_rounded, 'Receive'),
    (Icons.send_outlined, Icons.send_rounded, 'Send'),
    (Icons.settings_outlined, Icons.settings_rounded, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final body = IndexedStack(index: _i, children: [
      ReceiveTab(app: widget.app),
      SendTab(
        app: widget.app,
        onSent: () => setState(() => _i = 0), // watch progress on the Receive tab
        onOpenSettings: () => setState(() => _i = 2),
      ),
      SettingsTab(app: widget.app),
    ]);

    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth >= 720) {
        return Scaffold(
          body: Row(children: [
            NavigationRail(
              selectedIndex: _i,
              onDestinationSelected: (v) => setState(() => _i = v),
              labelType: NavigationRailLabelType.all,
              leading: const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: KayLogo(size: 56)),
              destinations: [
                for (final d in _items)
                  NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(child: body),
          ]),
        );
      }
      return Scaffold(
        body: body,
        bottomNavigationBar: NavigationBar(
          selectedIndex: _i,
          onDestinationSelected: (v) => setState(() => _i = v),
          destinations: [
            for (final d in _items) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
          ],
        ),
      );
    });
  }
}
