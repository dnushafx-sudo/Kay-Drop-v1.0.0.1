import 'package:flutter/material.dart';

import 'app_state.dart';
import 'ui/home_page.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = AppState();
  runApp(KayDropApp(app: app));
  app.init(); // async; a splash is shown until `app.ready`
}

class KayDropApp extends StatelessWidget {
  const KayDropApp({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (_, __) {
          final idx = app.ready ? app.settings.accentIndex.clamp(0, kAccents.length - 1) : 0;
          final accent = kAccents[idx].$2;
          return MaterialApp(
            title: 'KAY Drop',
            debugShowCheckedModeBanner: false,
            navigatorKey: app.navKey,
            scaffoldMessengerKey: app.messengerKey,
            theme: buildTheme(accent, Brightness.light),
            darkTheme: buildTheme(accent, Brightness.dark),
            themeMode: app.ready ? app.settings.themeMode : ThemeMode.dark,
            home: app.ready
                ? HomePage(app: app)
                : Scaffold(
                    body: Center(
                      child: app.fatal != null
                          ? Padding(padding: const EdgeInsets.all(24), child: SelectableText(app.fatal!))
                          : const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [KayLogo(size: 96), SizedBox(height: 16), CircularProgressIndicator()],
                            ),
                    ),
                  ),
          );
        },
      );
}
