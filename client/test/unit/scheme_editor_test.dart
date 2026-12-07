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

    await launch();
    await tap('Создать схему');
    await tap('Случайная схема');
    final previewTheme = Theme.of(tester.element(find.text('Предпросмотр')));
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
    await tap('Случайная схема');
    final swatch = find.byTooltip('Ярко-голубой');
    await tester.ensureVisible(swatch);
    await tester.tap(swatch);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Океан');
    await tap('Сохранить и применить');
    final saved = await readAppearance(prefs);
    expect(saved.current!.name, 'Океан');
    expect(
      saved.current!.colors[SchemeRole.background],
      const Color(0xff00ffff),
    );
    await launch();
    expect(find.text('Океан'), findsOneWidget);
    expect(find.text('Создать схему'), findsNothing);
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).colorScheme.surface,
      saved.current!.colors[SchemeRole.background],
    );
    await tester.tap(find.byTooltip('Редактировать схему'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ночь');
    await tap('Сохранить и применить');
    expect((await readAppearance(prefs)).custom!.name, 'Ночь');
    await tester.tap(find.byTooltip('Редактировать схему'));
    await tester.pumpAndSettle();
    await tap('Удалить схему');
    await tap('Удалить');
    expect((await readAppearance(prefs)).active, 'dark');
    expect(find.text('Ночь'), findsNothing);
  });
}
