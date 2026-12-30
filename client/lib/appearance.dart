import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'localization.dart';
import 'scheme_palette.dart';

export 'scheme_palette.dart';

enum SchemeFont {
  zxSpectrum('ZX Spectrum-7'),
  jetBrainsMono('JetBrains Mono'),
  firaCode('Fira Code'),
  ibmPlexMono('IBM Plex Mono'),
  robotoMono('Roboto Mono'),
  roboto('Roboto'),
  sourceCodePro('Source Code Pro'),
  martianMono('Martian Mono');

  const SchemeFont(this.family);
  final String family;

  static SchemeFont parse(Object? value) => values.firstWhere(
    (font) => font.family == value,
    orElse: () => zxSpectrum,
  );
}

enum SchemeRole {
  background,
  outgoing,
  incoming,
  button,
  badge,
  dateChip;

  String get label => switch (this) {
    background => strings.background,
    outgoing => strings.outgoingMessages,
    incoming => strings.incomingMessages,
    button => strings.buttons,
    badge => strings.unread,
    dateChip => strings.dateLabels,
  };
}

// The luminance where white and black have equal contrast is sqrt(.0525) - .05.
Color readableInk(Color fill) =>
    fill.computeLuminance() > .1791288 ? Colors.black : Colors.white;

extension PaletteSwitch on SchemePalette {
  Map<SchemeRole, Color> remap(
    Map<SchemeRole, Color> current,
    SchemePalette next,
  ) {
    final old = colors;
    return {
      for (final entry in current.entries)
        entry.key: next.swatches[old.indexOf(entry.value)].$1,
    };
  }
}

Map<SchemeRole, Color> randomPalette(
  Random random, [
  SchemePalette palette = SchemePalette.zxSpectrum,
]) {
  final colors = palette.colors..shuffle(random);
  return {for (final role in SchemeRole.values) role: colors[role.index]};
}

class UserScheme {
  static const scales = [100, 125, 150];

  UserScheme(
    Map<SchemeRole, Color> colors, {
    this.font = SchemeFont.zxSpectrum,
    this.palette = SchemePalette.zxSpectrum,
    this.scale = 100,
  }) : colors = Map.unmodifiable(colors);
  final int scale;
  String get name => strings.myTheme;
  final SchemeFont font;
  final SchemePalette palette;
  final Map<SchemeRole, Color> colors;
  bool get isLight =>
      readableInk(colors[SchemeRole.background]!) == Colors.black;
  Map<String, Object> toJson() => {
    'name': name,
    'font': font.family,
    'palette': palette.name,
    'scale': scale,
    'colors': {
      for (final entry in colors.entries)
        entry.key.name: entry.value.toARGB32(),
    },
  };

  static UserScheme? parse(Object? raw) {
    if (raw case {'colors': final Map values}) {
      final palette = SchemePalette.values.firstWhere(
        (p) => p.name == raw['palette'],
        orElse: () => SchemePalette.zxSpectrum,
      );
      final allowed = palette.colors;
      final colors = <SchemeRole, Color>{};
      for (final role in SchemeRole.values) {
        // A missing date color keeps the automatic tint, including older themes.
        if (role == SchemeRole.dateChip && !values.containsKey(role.name)) {
          continue;
        }
        final value = values[role.name];
        if (value is! int || !allowed.contains(Color(value))) return null;
        colors[role] = Color(value);
      }
      final scale = raw['scale'];
      return UserScheme(
        colors,
        font: SchemeFont.parse(raw['font']),
        palette: palette,
        scale: scale is int && scales.contains(scale) ? scale : 100,
      );
    }
    return null;
  }
}

class Appearance {
  const Appearance({this.active = 'dark', this.preset = 'dark', this.custom});
  final String active, preset;
  static const customId = 'custom';
  final UserScheme? custom;
  UserScheme? get current => active == customId ? custom : null;
  bool get isLight => current?.isLight ?? (active == 'light');

  String encode() => jsonEncode({
    'active': active,
    'preset': preset,
    'mode': isLight ? 'light' : 'dark',
    'custom': custom?.toJson(),
  });

  static Appearance decode(String? value) {
    if (value == 'light') {
      return const Appearance(active: 'light', preset: 'light');
    }
    if (value == null || value == 'dark') return const Appearance();
    try {
      final data = jsonDecode(value);
      if (data case {'active': final String id, 'preset': final String base}) {
        final preset = base == 'light' ? 'light' : 'dark';
        final custom = UserScheme.parse(data['custom']);
        final known =
            id == 'light' || id == 'dark' || (id == customId && custom != null);
        return Appearance(
          active: known ? id : preset,
          preset: preset,
          custom: custom,
        );
      }
    } on FormatException {
      /* Fall back to the default for unreadable preferences. */
    }
    return const Appearance();
  }
}

const _themeKey = 'appearance.spectrumTheme';
final themePreferencesProvider = Provider((ref) => SharedPreferencesAsync());
final initialAppearanceProvider = Provider((ref) => const Appearance());
Future<Appearance> readAppearance(SharedPreferencesAsync prefs) async =>
    Appearance.decode(await prefs.getString(_themeKey));
final appearanceProvider = NotifierProvider<AppearanceController, Appearance>(
  AppearanceController.new,
);

class AppearanceController extends Notifier<Appearance> {
  Future<void> _pending = Future.value();
  @override
  Appearance build() => ref.watch(initialAppearanceProvider);

  Future<void> _update(Appearance Function(Appearance) change) {
    final write = _pending.then((_) async {
      if (!ref.mounted) return;
      final next = change(state);
      await ref
          .read(themePreferencesProvider)
          .setString(_themeKey, next.encode());
      if (ref.mounted) state = next;
    });
    _pending = write.catchError((Object _) {});
    return write;
  }

  Future<void> select(String id) => _update(
    (a) => Appearance(
      active: id,
      preset: id == 'light' || id == 'dark' ? id : a.preset,
      custom: a.custom,
    ),
  );
  Future<void> save(UserScheme scheme) => _update(
    (a) => Appearance(
      active: Appearance.customId,
      preset: a.preset,
      custom: scheme,
    ),
  );
  Future<void> remove() =>
      _update((a) => Appearance(active: a.preset, preset: a.preset));
}

class ChatBubbleTheme extends ThemeExtension<ChatBubbleTheme> {
  const ChatBubbleTheme({required this.incoming, this.dateChip});
  final Color incoming;
  final Color? dateChip;
  @override
  ChatBubbleTheme copyWith({Color? incoming, Color? dateChip}) =>
      ChatBubbleTheme(
        incoming: incoming ?? this.incoming,
        dateChip: dateChip ?? this.dateChip,
      );
  @override
  ChatBubbleTheme lerp(ChatBubbleTheme? other, double t) => ChatBubbleTheme(
    incoming: Color.lerp(incoming, other?.incoming ?? incoming, t)!,
    dateChip: t < .5 ? dateChip : other?.dateChip,
  );
}
