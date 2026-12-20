import 'package:material_ui/material_ui.dart';

import 'appearance.dart';

const _blue = Color(0xFF0000CD);
const _cyan = Color(0xFF00FFFF);
const _yellow = Color(0xFFFFFF00);
const _paper = Color(0xFFCDCDCD);
const _black = Colors.black;
const _white = Colors.white;

final spectrumLight = _theme(false);
final spectrumBlack = _theme(true);

ThemeData _theme(bool dark) {
  final surface = dark ? _black : _white;
  final ink = dark ? _white : _black;
  final panel = dark ? _black : _paper;
  final accent = dark ? _cyan : _blue;
  final scheme = ColorScheme(
    brightness: dark ? Brightness.dark : Brightness.light,
    primary: accent,
    onPrimary: dark ? _black : _white,
    primaryContainer: _blue,
    onPrimaryContainer: dark ? _yellow : _white,
    secondary: dark ? _yellow : _blue,
    onSecondary: dark ? _black : _white,
    secondaryContainer: dark ? _cyan : _blue,
    onSecondaryContainer: dark ? _black : _white,
    tertiary: dark ? const Color(0xFFFF00FF) : const Color(0xFFCD00CD),
    onTertiary: _black,
    error: dark ? const Color(0xFFFF0000) : const Color(0xFFCD0000),
    onError: dark ? _black : _white,
    surface: surface,
    onSurface: ink,
    surfaceContainerLowest: surface,
    surfaceContainerLow: surface,
    surfaceContainer: surface,
    surfaceContainerHigh: panel,
    surfaceContainerHighest: panel,
    onSurfaceVariant: ink,
    outline: dark ? _paper : _black,
    outlineVariant: _paper,
    surfaceTint: Colors.transparent,
  );
  const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(4)),
  );
  return ThemeData(
    fontFamily: SchemeFont.zxSpectrum.family,
    colorScheme: scheme,
    scaffoldBackgroundColor: surface,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: shape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(shape: shape),
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: surface,
      foregroundColor: ink,
    ),
  );
}

Map<SchemeRole, Color> presetColors(bool light) {
  final scheme = (light ? spectrumLight : spectrumBlack).colorScheme;
  return {
    SchemeRole.background: scheme.surface,
    SchemeRole.outgoing: scheme.primaryContainer,
    SchemeRole.incoming: scheme.surfaceContainerHigh,
    SchemeRole.button: scheme.primary,
    SchemeRole.badge: scheme.error,
  };
}

ThemeData customTheme(UserScheme custom) {
  final base = custom.isLight ? spectrumLight : spectrumBlack;
  final colors = custom.colors;
  final bg = colors[SchemeRole.background]!,
      button = colors[SchemeRole.button]!,
      badge = colors[SchemeRole.badge]!;
  final ink = readableInk(bg), outgoing = colors[SchemeRole.outgoing]!;
  final accent = contrastRatio(button, bg) >= 4.5 ? button : ink;
  final scheme = base.colorScheme.copyWith(
    primary: accent,
    onPrimary: readableInk(accent),
    primaryContainer: outgoing,
    onPrimaryContainer: readableInk(outgoing),
    secondary: accent,
    onSecondary: readableInk(accent),
    surface: bg,
    onSurface: ink,
    onSurfaceVariant: ink,
    outline: ink,
    outlineVariant: ink.withValues(alpha: .4),
    surfaceContainerLowest: bg,
    surfaceContainerLow: bg,
    surfaceContainer: bg,
    surfaceContainerHigh: bg,
    surfaceContainerHighest: bg,
  );
  // Build typography against the chosen surface so default Text widgets inherit legible ink.
  final textTheme = base.textTheme.apply(
    fontFamily: custom.font.family,
    bodyColor: ink,
    displayColor: ink,
  );
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: bg,
    textTheme: textTheme,
    primaryTextTheme: base.primaryTextTheme.apply(
      fontFamily: custom.font.family,
    ),
    extensions: [
      ChatBubbleTheme(
        incoming: colors[SchemeRole.incoming]!,
        dateChip: colors[SchemeRole.dateChip],
      ),
    ],
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: bg,
      foregroundColor: ink,
    ),
    badgeTheme: BadgeThemeData(
      backgroundColor: badge,
      textColor: readableInk(badge),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: button,
        foregroundColor: readableInk(button),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(4)),
        ),
      ),
    ),
  );
}

double contrastRatio(Color first, Color second) {
  final a = first.computeLuminance() + .05, b = second.computeLuminance() + .05;
  return a > b ? a / b : b / a;
}
