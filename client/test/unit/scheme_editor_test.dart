import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/settings.dart';
import 'package:material_ui/material_ui.dart';

import '../theme_test.dart' show MemoryPreferences;

void main() {
  test('previous selections survive the upgrade and random colors use the ZX palette', () {
    expect(Appearance.decode('light').active, 'light');
    expect(Appearance.decode(null).active, 'dark');
    final random = Random(123);
    for (var i = 0; i < 50; i++) {
      final palette = randomPalette(random);
      expect(palette.values.toSet(), hasLength(5));
      expect(palette.values.every(zxColors.containsKey), isTrue);
      for (final color in palette.values) {
        final ink = readableInk(color);
        final l = color.computeLuminance();
        expect(
          ink == Colors.black ? (l + .05) / .05 : 1.05 / (l + .05),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
  });
  test('missing or unknown fonts preserve the saved palette and use ZX', () {
    final original = UserScheme('Старая', randomPalette(Random(12)));
    final data = original.toJson()..remove('font');
    for (final value in [
      data,
      {...data, 'font': 'unknown'},
    ]) {
      final restored = UserScheme.parse(value)!;
      expect(restored.colors, original.colors);
      expect(restored.font.family, 'ZX Spectrum-7');
    }
  });

  testWidgets('randomize, cancel, customize, restore, rename and delete', (
    tester,
  ) async {
    final prefs = MemoryPreferences();
    Future<void> launch() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            themePreferencesProvider.overrideWithValue(prefs),
            initialAppearanceProvider.overrideWithValue(
              await readAppearance(prefs),
            ),
          ],
          child: const MyApp(home: SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final target = find.text(label).last;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    ThemeData preview() => Theme.of(tester.element(find.text('Предпросмотр')));
    ThemeData applied() => Theme.of(tester.element(find.byType(SettingsPage)));

    await launch();
    await tap('Создать схему');
    expect(preview().textTheme.bodyMedium!.fontFamily, 'ZX Spectrum-7');
    await tap('Шрифт');
    for (final family in const [
      'JetBrains Mono',
      'Fira Code',
      'IBM Plex Mono',
      'Roboto Mono',
      'Roboto',
      'Source Code Pro',
      'Martian Mono',
    ]) {
      final sample = tester.widget<Text>(find.text(family).last);
      expect(sample.style!.fontFamily, family);
    }
    await tap('Fira Code');
    expect(preview().textTheme.bodyMedium!.fontFamily, 'Fira Code');
    await tap('Случайная схема');
    final previewTheme = preview();
    expect(previewTheme.textTheme.bodyMedium!.fontFamily, isNot('Fira Code'));
    final fills = {
      previewTheme.colorScheme.surface,
      previewTheme.colorScheme.primaryContainer,
      previewTheme.extension<IncomingBubbleTheme>()!.fill,
      previewTheme.filledButtonTheme.style!.backgroundColor!.resolve({}),
      previewTheme.badgeTheme.backgroundColor,
    };
    expect(fills, hasLength(5));
    expect(fills.every(zxColors.containsKey), isTrue);
    await tap('Отмена');
    expect(prefs.values, isEmpty);
    await tap('Создать схему');
    expect(preview().textTheme.bodyMedium!.fontFamily, 'ZX Spectrum-7');
    await tap('Шрифт');
    await tap('JetBrains Mono');
    await tap('Случайная схема');
    final generated = preview().textTheme.bodyMedium!.fontFamily!;
    expect(generated, isNot('JetBrains Mono'));
    expect(find.text(generated), findsOneWidget);
    final swatch = find.byTooltip('Ярко-голубой');
    await tester.ensureVisible(swatch);
    await tester.tap(swatch);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Океан');
    await tap('Сохранить и применить');
    final saved = await readAppearance(prefs);
    expect(saved.current!.name, 'Океан');
    expect(saved.current!.font.family, generated);
    expect(
      saved.current!.colors[SchemeRole.background],
      const Color(0xff00ffff),
    );
    await launch();
    expect(find.text('Океан'), findsOneWidget);
    expect(applied().textTheme.bodyMedium!.fontFamily, generated);
    expect(applied().primaryTextTheme.titleLarge!.fontFamily, generated);
    expect(find.text('Создать схему'), findsNothing);
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).colorScheme.surface,
      saved.current!.colors[SchemeRole.background],
    );
    await tester.tap(find.byTooltip('Редактировать схему'));
    await tester.pumpAndSettle();
    expect(preview().textTheme.titleLarge!.fontFamily, generated);
    await tap('Шрифт');
    await tap('Roboto');
    expect(preview().textTheme.bodyMedium!.fontFamily, 'Roboto');
    await tester.enterText(find.byType(TextField), 'Ночь');
    await tap('Сохранить и применить');
    expect((await readAppearance(prefs)).custom!.name, 'Ночь');
    expect(applied().textTheme.bodyLarge!.fontFamily, 'Roboto');
    await launch();
    expect(applied().textTheme.bodyMedium!.fontFamily, 'Roboto');
    await tester.tap(find.byTooltip('Редактировать схему'));
    await tester.pumpAndSettle();
    await tap('Удалить схему');
    await tap('Удалить');
    expect((await readAppearance(prefs)).active, 'dark');
    expect(find.text('Ночь'), findsNothing);
    expect(applied().textTheme.bodyMedium!.fontFamily, 'ZX Spectrum-7');
  });
}
