import 'package:flutter/material.dart';

/// Accent colours selectable in Settings.
const List<(String, Color)> kAccents = [
  ('Emerald', Color(0xFF4FE3A5)),
  ('Ocean', Color(0xFF4DA3FF)),
  ('Violet', Color(0xFFA78BFA)),
  ('Sunset', Color(0xFFFF9F5A)),
  ('Rose', Color(0xFFFF6B9A)),
];

bool isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color cardColor(BuildContext c) => isDark(c) ? const Color(0xFF1A1E1D) : Colors.white;
Color mutedColor(BuildContext c) => isDark(c) ? const Color(0xFF9AA5A0) : const Color(0xFF6B7772);
Color lineColor(BuildContext c) => isDark(c) ? const Color(0x1AFFFFFF) : const Color(0x1A000000);

ThemeData buildTheme(Color accent, Brightness b) {
  final dark = b == Brightness.dark;
  final primary = dark ? accent : Color.lerp(accent, Colors.black, 0.4)!;
  final bg = dark ? const Color(0xFF101312) : const Color(0xFFF3F6F4);
  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: b).copyWith(
    primary: primary,
    onPrimary: dark ? const Color(0xFF04231A) : Colors.white,
    surface: bg,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: bg,
    appBarTheme: AppBarTheme(backgroundColor: bg, elevation: 0, scrolledUnderElevation: 0),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: dark ? const Color(0xFF131716) : Colors.white,
      indicatorColor: primary.withAlpha(dark ? 55 : 40),
      indicatorShape: const StadiumBorder(),
    ),
    dividerTheme: DividerThemeData(
      color: dark ? const Color(0x14FFFFFF) : const Color(0x14000000),
      space: 1,
      thickness: 1,
    ),
  );
}

/// The app logo: a rounded diamond with a soft glow (no letter).
class KayLogo extends StatelessWidget {
  const KayLogo({super.key, this.size = 64});
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.primary;
    return SizedBox(
      width: size,
      height: size,
      child: Center(
        child: Transform.rotate(
          angle: 0.785398, // 45 degrees
          child: Container(
            width: size * 0.66,
            height: size * 0.66,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size * 0.2),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color.lerp(c, Colors.white, 0.4)!, c],
              ),
              boxShadow: [BoxShadow(color: c.withAlpha(90), blurRadius: size * 0.3, offset: Offset(0, size * 0.06))],
            ),
          ),
        ),
      ),
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 1.6, color: mutedColor(context)),
      );
}

class SoftCard extends StatelessWidget {
  const SoftCard({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.padding = const EdgeInsets.all(16),
    this.radius = 24,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Material(
      color: selected ? primary.withAlpha(isDark(context) ? 36 : 28) : cardColor(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: selected ? primary.withAlpha(170) : lineColor(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, onLongPress: onLongPress, child: Padding(padding: padding, child: child)),
    );
  }
}

class IconBox extends StatelessWidget {
  const IconBox({super.key, required this.icon, this.size = 48, this.active = false});
  final IconData icon;
  final double size;
  final bool active;
  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: active ? primary.withAlpha(40) : (isDark(context) ? const Color(0x14FFFFFF) : const Color(0x0F000000)),
        borderRadius: BorderRadius.circular(size * 0.32),
      ),
      child: Icon(icon, size: size * 0.5, color: active ? primary : mutedColor(context)),
    );
  }
}

/// Centers content and limits its width on large (desktop) windows.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: child));
}
