import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/settings.dart';
import 'package:kitchentable/spectrum_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../theme_test.dart' show MemoryPreferences;

void main() {
  test(
    'all 15 palettes support reversible changes, randomization and storage',
    () {
      expect(SchemePalette.values, hasLength(15));
      expect(SchemePalette.values.map((p) => p.label).toSet(), hasLength(15));
      final random = Random(87);
      final zx = SchemePalette.zxSpectrum;
      for (final palette in SchemePalette.values) {
        expect(palette.colors, hasLength(15));
        expect(palette.colors.toSet(), hasLength(15));
        for (final light in [false, true]) {
          final original = {
            ...presetColors(light),
            SchemeRole.dateChip: zx.colors[7],
          };
          final changed = zx.remap(original, palette);
          expect(changed.values.every(palette.colors.contains), isTrue);
          expect(palette.remap(changed, zx), original);
        }
        final fills = randomPalette(random, palette);
        expect(fills.values.toSet(), hasLength(SchemeRole.values.length));
        expect(fills.values.every(palette.colors.contains), isTrue);
        final custom = UserScheme(
          fills,
          palette: palette,
          font: SchemeFont.roboto,
        );
        final saved = Appearance(active: Appearance.customId, custom: custom);
        final restored = Appearance.decode(saved.encode()).current!;
        expect(restored.palette, palette);
        expect(restored.colors, fills);
        expect(restored.font, SchemeFont.roboto);
        for (final color in palette.colors) {
          expect(
            contrastRatio(color, readableInk(color)),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );

  test(
    'old ZX schemes retain all colors and invalid combinations are rejected',
    () {
      final original = UserScheme(presetColors(false));
      final legacy = original.toJson()
        ..remove('palette')
        ..['name'] = 'Ночь';
      final restored = UserScheme.parse(legacy)!;
      expect(restored.name, 'Моя');
      expect(restored.toJson()['name'], 'Моя');
      expect(restored.palette, SchemePalette.zxSpectrum);
      expect(restored.colors, original.colors);
      expect(UserScheme.parse({...legacy, 'palette': 'pastelCandy'}), isNull);
    },
  );

  testWidgets(
    'a narrow screen supports changing, saving and reopening a pastel palette',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final prefs = MemoryPreferences();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [themePreferencesProvider.overrideWithValue(prefs)],
          child: const MyApp(home: SettingsPage()),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Создать схему'));
      expect(find.byType(TextField), findsNothing);
      expect(find.byIcon(Icons.font_download_outlined), findsOneWidget);
      expect(find.byIcon(Icons.palette_outlined), findsOneWidget);
      await tap(find.text('ZX Spectrum'));
      await tester.drag(find.byType(ListView).last, const Offset(0, -420));
      await tester.pumpAndSettle();
      await tap(find.text('Зефир').last);
      final palette = SchemePalette.pastelCandy;
      expect(
        Theme.of(tester.element(find.text('Предпросмотр'))).colorScheme.surface,
        palette.colors.first,
      );
      await tap(find.byTooltip(palette.swatches[4].$2));
      await tap(find.text('Сохранить и применить'));
      final saved = (await readAppearance(prefs)).current!;
      expect(saved.palette, palette);
      expect(saved.colors[SchemeRole.background], palette.colors[4]);
      await tap(find.byTooltip('Редактировать схему'));
      expect(find.text('Зефир'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test('previous selections survive the upgrade and random colors use the ZX palette', () {
    expect(Appearance.decode('light').active, 'light');
    expect(Appearance.decode(null).active, 'dark');
    final random = Random(123);
    for (var i = 0; i < 50; i++) {
      final palette = randomPalette(random);
      expect(palette.values.toSet(), hasLength(SchemeRole.values.length));
      expect(
        palette.values.every(SchemePalette.zxSpectrum.colors.contains),
        isTrue,
      );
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
    final original = UserScheme(randomPalette(Random(12)));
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

  testWidgets('date chip preview selects its own color, persists and resets', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = MemoryPreferences();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [themePreferencesProvider.overrideWithValue(prefs)],
        child: const MyApp(home: SettingsPage()),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    final today = find.text('Сегодня');
    final target = find
        .ancestor(of: today, matching: find.byType(GestureDetector))
        .first;
    Color? fill() {
      final chip = find
          .ancestor(of: today, matching: find.byType(Container))
          .first;
      final decoration = tester.widget<Container>(chip).decoration;
      return (decoration as ShapeDecoration).color;
    }

    Color? ink() => tester.widget<Text>(find.text('Сегодня')).style?.color;
    await tap(find.text('Создать схему'));
    final original = fill();
    await tap(target);
    expect(find.text('Плашки дат'), findsOneWidget);
    await tap(find.byTooltip('Ярко-жёлтый'));
    expect(fill(), const Color(0xffffff00));
    expect(ink(), Colors.black);
    await tap(find.byTooltip('Синий'));
    expect(fill(), const Color(0xff0000cd));
    expect(ink(), Colors.white);
    await tap(find.text('Сохранить и применить'));
    final saved = (await readAppearance(prefs)).current!;
    expect(saved.colors[SchemeRole.background], Colors.black);
    expect(saved.colors[SchemeRole.dateChip], const Color(0xff0000cd));
    await tap(find.byTooltip('Редактировать схему'));
    expect(fill(), const Color(0xff0000cd));
    await tap(find.text('Элемент'));
    expect(find.byIcon(Icons.calendar_today_outlined), findsOneWidget);
    await tap(find.text('Плашки дат').last);
    await tap(find.text('Авто'));
    expect(fill(), original);
    await tap(find.text('Сохранить и применить'));
    expect((await readAppearance(prefs)).current!.colors, presetColors(false));
  });

  testWidgets(
    'randomize, cancel, customize, restore, edit and delete My theme',
    (tester) async {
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

      ThemeData preview() =>
          Theme.of(tester.element(find.text('Предпросмотр')));
      ThemeData applied() =>
          Theme.of(tester.element(find.byType(SettingsPage)));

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
        previewTheme.extension<ChatBubbleTheme>()!.incoming,
        previewTheme.extension<ChatBubbleTheme>()!.dateChip,
        previewTheme.filledButtonTheme.style!.backgroundColor!.resolve({}),
        previewTheme.badgeTheme.backgroundColor,
      };
      expect(fills, hasLength(SchemeRole.values.length));
      final palette = SchemePalette.values.singleWhere(
        (p) => find.text(p.label).evaluate().isNotEmpty,
      );
      expect(palette, isNot(SchemePalette.zxSpectrum));
      expect(fills.every(palette.colors.contains), isTrue);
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
      await tap('Палитра');
      await tester.drag(find.byType(ListView).last, const Offset(0, 780));
      await tester.pumpAndSettle();
      await tap('ZX Spectrum');
      final swatch = find.byTooltip('Ярко-голубой');
      await tester.ensureVisible(swatch);
      await tester.tap(swatch);
      await tester.pumpAndSettle();
      await tap('Сохранить и применить');
      final saved = await readAppearance(prefs);
      expect(saved.current!.name, 'Моя');
      expect(saved.current!.font.family, generated);
      expect(
        saved.current!.colors[SchemeRole.background],
        const Color(0xff00ffff),
      );
      await launch();
      expect(find.text('Моя'), findsOneWidget);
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
      expect(find.byType(TextField), findsNothing);
      await tap('Сохранить и применить');
      expect((await readAppearance(prefs)).custom!.name, 'Моя');
      expect(applied().textTheme.bodyLarge!.fontFamily, 'Roboto');
      await launch();
      expect(applied().textTheme.bodyMedium!.fontFamily, 'Roboto');
      await tester.tap(find.byTooltip('Редактировать схему'));
      await tester.pumpAndSettle();
      await tap('Удалить схему');
      await tap('Удалить');
      expect((await readAppearance(prefs)).active, 'dark');
      expect(find.text('Моя'), findsNothing);
      expect(applied().textTheme.bodyMedium!.fontFamily, 'ZX Spectrum-7');
    },
  );
}
