import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

final zxColors = Map<Color, String>.unmodifiable({
  Color(0xff000000): 'Чёрный',
  Color(0xff0000cd): 'Синий',
  Color(0xffcd0000): 'Красный',
  Color(0xffcd00cd): 'Пурпурный',
  Color(0xff00cd00): 'Зелёный',
  Color(0xff00cdcd): 'Голубой',
  Color(0xffcdcd00): 'Жёлтый',
  Color(0xffcdcdcd): 'Серый',
  Color(0xff0000ff): 'Ярко-синий',
  Color(0xffff0000): 'Ярко-красный',
  Color(0xffff00ff): 'Ярко-пурпурный',
  Color(0xff00ff00): 'Ярко-зелёный',
  Color(0xff00ffff): 'Ярко-голубой',
  Color(0xffffff00): 'Ярко-жёлтый',
  Color(0xffffffff): 'Белый',
});

enum SchemeRole {
  background('Фон'),
  outgoing('Свои сообщения'),
  incoming('Входящие сообщения'),
  button('Кнопки'),
  badge('Непрочитанные');

  const SchemeRole(this.label);
  final String label;
}

// The luminance where white and black have equal contrast is sqrt(.0525) - .05.
Color readableInk(Color fill) =>
    fill.computeLuminance() > .1791288 ? Colors.black : Colors.white;

Map<SchemeRole, Color> randomPalette(Random random) {
  final colors = zxColors.keys.toList()..shuffle(random);
  return {for (final role in SchemeRole.values) role: colors[role.index]};
}

class UserScheme {
  UserScheme(this.id, this.name, Map<SchemeRole, Color> colors)
    : colors = Map.unmodifiable(colors);
  final String id, name;
  final Map<SchemeRole, Color> colors;
  bool get isLight =>
      readableInk(colors[SchemeRole.background]!) == Colors.black;
  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'colors': {
      for (final entry in colors.entries)
        entry.key.name: entry.value.toARGB32(),
    },
  };

  static UserScheme? parse(Object? raw) {
    if (raw case {
      'id': final String id,
      'name': final String name,
      'colors': final Map values,
    }) {
      if (id.isEmpty || id == 'light' || id == 'dark' || name.trim().isEmpty) {
        return null;
      }
      final colors = <SchemeRole, Color>{};
      for (final role in SchemeRole.values) {
        final value = values[role.name];
        if (value is! int || !zxColors.containsKey(Color(value))) return null;
        colors[role] = Color(value);
      }
      return UserScheme(id, name, colors);
    }
    return null;
  }
}

class Appearance {
  const Appearance({
    this.active = 'dark',
    this.preset = 'dark',
    this.schemes = const [],
  });
  final String active, preset;
  final List<UserScheme> schemes;
  UserScheme? get current => schemes.where((s) => s.id == active).firstOrNull;
  bool get isLight => current?.isLight ?? (active == 'light');

  String encode() => jsonEncode({
    'active': active,
    'preset': preset,
    'mode': isLight ? 'light' : 'dark',
    'schemes': schemes.map((s) => s.toJson()).toList(),
  });

  static Appearance decode(String? value) {
    if (value == 'light') {
      return const Appearance(active: 'light', preset: 'light');
    }
    if (value == null || value == 'dark') return const Appearance();
    try {
      final data = jsonDecode(value);
      if (data case {
        'active': final String id,
        'preset': final String base,
        'schemes': final List list,
      }) {
        final preset = base == 'light' ? 'light' : 'dark';
        final schemes = list
            .map(UserScheme.parse)
            .whereType<UserScheme>()
            .toList();
        return Appearance(
          active:
              id == 'light' || id == 'dark' || schemes.any((s) => s.id == id)
              ? id
              : preset,
          preset: preset,
          schemes: schemes,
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
      schemes: a.schemes,
    ),
  );
  Future<void> save(UserScheme scheme) => _update((a) {
    final index = a.schemes.indexWhere((s) => s.id == scheme.id);
    final schemes = [...a.schemes];
    if (index < 0) {
      schemes.add(scheme);
    } else {
      schemes[index] = scheme;
    }
    return Appearance(active: scheme.id, preset: a.preset, schemes: schemes);
  });
  Future<void> remove(String id) => _update(
    (a) => Appearance(
      active: a.active == id ? a.preset : a.active,
      preset: a.preset,
      schemes: a.schemes.where((s) => s.id != id).toList(),
    ),
  );
}

// Incoming chat bubbles have a separate fill from menus and dialogs.
class IncomingBubbleTheme extends ThemeExtension<IncomingBubbleTheme> {
  const IncomingBubbleTheme(this.fill);
  final Color fill;
  @override
  IncomingBubbleTheme copyWith({Color? fill}) =>
      IncomingBubbleTheme(fill ?? this.fill);
  @override
  IncomingBubbleTheme lerp(IncomingBubbleTheme? other, double t) =>
      IncomingBubbleTheme(Color.lerp(fill, other?.fill ?? fill, t)!);
}
