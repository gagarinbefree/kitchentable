import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:kitchentable/profiles.dart';
import 'package:kitchentable/settings.dart';
import 'package:kitchentable/spectrum_theme.dart';
import 'package:kitchentable/winter.dart';
import 'package:material_ui/material_ui.dart';

import '../support/device_preferences.dart';
import '../support/direct_fake.dart';

void main() {
  testWidgets(
    'Windows skips the inbox menu button but lets the popup take focus',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(DirectFake()),
            savedPhotosProvider.overrideWith((ref) async => const <String>[]),
            profilePreferencesProvider.overrideWithValue(DevicePreferences()),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      final menu = find.byTooltip('Меню');
      final dots = find.descendant(
        of: menu,
        matching: find.byIcon(Icons.more_vert),
      );
      final button = Focus.of(tester.element(dots));
      expect(button.canRequestFocus, isFalse);
      Focus.of(tester.element(find.byIcon(Icons.settings_outlined)))
          .requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(button.hasFocus, isFalse);

      Future<void> openMenu() async {
        expect(find.text('Добавить абонента'), findsNothing);
        await tester.tap(dots, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(find.text('Сохранённые фото'), findsOneWidget);
        expect(find.text('Добавить абонента'), findsOneWidget);
        expect(find.text('Создать группу'), findsOneWidget);
      }

      await openMenu();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Сохранённые фото'), findsNothing);
      expect(button.hasFocus, isFalse);

      await openMenu();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(SavedPhotos), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(button.hasFocus, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('inbox logo sits midway between settings and the aligned menus', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final month in [1, 7]) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localClockProvider.overrideWithValue(
              () => DateTime(2028, month, 5),
            ),
            directTransportProvider.overrideWithValue(
              DirectFake()..peers.add(100002),
            ),
            profilePreferencesProvider.overrideWithValue(DevicePreferences()),
          ],
          child: const MyApp(),
        ),
      );
      for (final size in [const Size(360, 720), const Size(1024, 640)]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        final gear = tester.getCenter(find.byIcon(Icons.settings_outlined)).dx;
        final logo = tester.getCenter(find.byType(SpectrumStripes)).dx;
        double menu(String tooltip) => tester
            .getCenter(
              find.descendant(
                of: find.byTooltip(tooltip),
                matching: find.byIcon(Icons.more_vert),
              ),
            )
            .dx;
        final right = menu('Меню');
        expect(logo - gear, closeTo(right - logo, .01));
        expect(logo - gear, greaterThanOrEqualTo(48));
        expect(right, menu('Мой профиль'));
        expect(right, menu('Редактировать имя абонента 100002'));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  test('the winter season repeats across local year boundaries', () {
    for (final year in [2026, 2027, 2028, 2031]) {
      expect(isWinterSeason(DateTime(year, 12, 19, 23, 59, 59)), isFalse);
      expect(isWinterSeason(DateTime(year, 12, 20)), isTrue);
      expect(isWinterSeason(DateTime(year, 12, 31)), isTrue);
      expect(isWinterSeason(DateTime(year + 1, 1, 1)), isTrue);
      expect(isWinterSeason(DateTime(year + 1, 1, 14, 23, 59, 59)), isTrue);
      expect(isWinterSeason(DateTime(year + 1, 1, 15)), isFalse);
      expect(isWinterSeason(DateTime(year, 7, 1)), isFalse);
    }
  });

  testWidgets('midnight and resume switch the background and logo together', (
    tester,
  ) async {
    var now = DateTime(2027, 12, 19, 23, 59, 59);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localClockProvider.overrideWithValue(() => now)],
        child: const MaterialApp(
          home: Scaffold(
            body: SeasonalBody(child: Center(child: SpectrumStripes())),
          ),
        ),
      ),
    );
    final hat = find.byType(Image);
    final snow = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is SnowPainter,
    );
    final before = tester.getRect(find.byType(SpectrumStripes));
    expect(hat, findsNothing);
    expect(snow, findsNothing);
    now = DateTime(2027, 12, 20);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(hat, findsOneWidget);
    expect(snow, findsOneWidget);
    expect(tester.getRect(find.byType(SpectrumStripes)), before);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    now = DateTime(2028, 1, 15);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(hat, findsNothing);
    expect(snow, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'snow follows the palette, leaves controls usable and adapts to resizing',
    (tester) async {
      var taps = 0;
      for (final theme in [
        spectrumBlack,
        spectrumLight,
        customTheme(
          UserScheme({...presetColors(false), SchemeRole.button: Colors.amber}),
        ),
      ]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localClockProvider.overrideWithValue(() => DateTime(2029, 1, 2)),
            ],
            child: MaterialApp(
              theme: theme,
              home: Scaffold(
                body: SeasonalBody(
                  child: Center(
                    child: TextButton(
                      onPressed: () => taps++,
                      child: const Text('OK'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final snow = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is SnowPainter,
        );
        final painter =
            tester.widget<CustomPaint>(snow).painter! as SnowPainter;
        expect(
          painter.color,
          theme == spectrumBlack
              ? Colors.white
              : theme == spectrumLight
              ? Colors.black
              : Colors.amber,
        );
        final canvas = TestRecordingCanvas();
        painter.paint(canvas, const Size(320, 680));
        final opacity = canvas.invocations
            .map((call) => call.invocation)
            .where((call) => call.memberName == #drawPath)
            .map((call) => (call.positionalArguments.last as Paint).color.a);
        expect(opacity, isNotEmpty);
        // Paint rounds alpha to 8 bits on some platforms.
        expect(
          opacity,
          everyElement(
            theme == spectrumLight
                ? inInclusiveRange(.058, .092)
                : inInclusiveRange(.118, .172),
          ),
        );
        await tester.tap(find.text('OK'));
        await tester.binding.setSurfaceSize(const Size(320, 680));
        await tester.pumpAndSettle();
        expect(tester.getSize(snow), const Size(320, 680));
        await tester.binding.setSurfaceSize(null);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      expect(taps, 3);
    },
  );
}
