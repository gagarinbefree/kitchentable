import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/settings.dart';
import 'package:kitchentable/spectrum_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../groups_test.dart' show MemoryGroups;
import '../support/direct_fake.dart';
import '../theme_test.dart' show MemoryPreferences;

void main() {
  test('old schemes and unsupported scales use 100%', () {
    final old = UserScheme(presetColors(false)).toJson()..remove('scale');
    expect(UserScheme.parse(old)!.scale, 100);
    for (final value in [0, 115, 175, 200, '150', null]) {
      expect(UserScheme.parse({...old, 'scale': value})!.scale, 100);
    }
    for (final scale in [100, 125, 150]) {
      final saved = UserScheme(presetColors(true), scale: scale);
      expect(UserScheme.parse(saved.toJson())!.scale, scale);
    }
  });

  testWidgets(
    'scale changes preview, survives randomization and resets on a preset',
    (tester) async {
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
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      double width() => tester.getSize(find.byType(Scaffold).first).width;
      double previewScale() => tester
          .renderObject<RenderBox>(find.text('Сегодня'))
          .getTransformTo(null)
          .getMaxScaleOnAxis();
      await tap(find.text('Создать схему'));
      expect(previewScale(), 1);
      await tap(find.text('100%'));
      for (final value in [100, 125, 150]) {
        expect(find.text('$value%'), findsWidgets);
      }
      expect(find.text('175%'), findsNothing);
      await tap(find.text('150%').last);
      expect(previewScale(), closeTo(1.5, .001));
      await tap(find.text('Случайная схема'));
      expect(previewScale(), closeTo(1.5, .001));
      await tap(find.text('Сохранить и применить'));
      expect((await readAppearance(prefs)).current!.scale, 150);
      expect(width(), closeTo(320 / 1.5, .01));
      await tester.scrollUntilVisible(
        find.byTooltip('Редактировать схему'),
        100,
      );
      await tap(find.byTooltip('Редактировать схему'));
      expect(find.text('150%'), findsOneWidget);
      expect(previewScale(), closeTo(1.5, .001));
      await tap(find.text('150%'));
      await tap(find.text('125%').last);
      expect(previewScale(), closeTo(1.25, .001));
      await tap(find.text('Отмена'));
      expect(width(), closeTo(320 / 1.5, .01));
      await tap(find.text('Чёрная'));
      expect(width(), 320);
      expect((await readAppearance(prefs)).custom!.scale, 150);
    },
  );

  for (final scale in [100, 125, 150]) {
    testWidgets('inbox, chat and keyboard at $scale%', (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = DirectFake()
        ..peers.add(100002)
        ..rows.add(Message(1, 100002, 'Hi', DateTime(2026), recipient: 100001));
      final initial = Appearance(
        active: Appearance.customId,
        custom: UserScheme(presetColors(false), scale: scale),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            initialAppearanceProvider.overrideWithValue(initial),
            directTransportProvider.overrideWithValue(api),
          ],
          child: const MyApp(),
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      final settings = tester.renderObject<RenderBox>(
        find.byIcon(Icons.settings_outlined),
      );
      expect(
        settings.getTransformTo(null).getMaxScaleOnAxis(),
        closeTo(scale / 100, .001),
      );
      await tester.tap(find.text('Абонент 100002'));
      await tester.pumpAndSettle();
      expect(api.confirmations, contains((1, ReceiptKind.read)));
      await tester.enterText(find.byType(TextField), 'Draft');
      tester.view.viewInsets = const FakeViewPadding(bottom: 270);
      await tester.pumpAndSettle();
      final input = tester.element(find.byType(TextField));
      expect(MediaQuery.sizeOf(input).width, closeTo(32000 / scale, .01));
      final send = find.byTooltip('Отправить');
      expect(tester.getBottomRight(send).dy, lessThanOrEqualTo(410));
      expect(tester.getTopLeft(send).dx, greaterThan(0));
      tester.view.resetViewInsets();
      tester.view.physicalSize = const Size(680, 320);
      await tester.pumpAndSettle();
      expect(find.text('Draft'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Абонент 100002').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    '150% keeps system text scaling, insets and pointer coordinates',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 2;
      tester.view.padding = const FakeViewPadding(top: 60);
      tester.platformDispatcher.textScaleFactorTestValue = 1.2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final theme = Appearance(
        active: Appearance.customId,
        custom: UserScheme(presetColors(false), scale: 150),
      );
      var clicked = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [initialAppearanceProvider.overrideWithValue(theme)],
          child: MyApp(
            home: Scaffold(
              body: SafeArea(
                child: Align(
                  alignment: Alignment.topRight,
                  child: IconButton(
                    onPressed: () => clicked = true,
                    icon: const Icon(Icons.settings),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final button = find.byType(IconButton);
      final context = tester.element(button);
      expect(MediaQuery.textScalerOf(context).scale(10), closeTo(12, .01));
      expect(tester.getTopRight(button).dy, closeTo(30, .01));
      expect(tester.getTopRight(button).dx, closeTo(720, .01));
      await tester.tapAt(const Offset(690, 63));
      expect(clicked, isTrue);
    },
  );

  testWidgets(
    'a restored 150% scheme leaves group send and attachments usable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      await groups.create('g', 'Кухня', [100002], 'Я');
      final scheme = Appearance(
        active: Appearance.customId,
        custom: UserScheme(presetColors(true), scale: 150),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            initialAppearanceProvider.overrideWithValue(
              Appearance.decode(scheme.encode()),
            ),
            groupStoreProvider.overrideWithValue(groups),
            directTransportProvider.overrideWithValue(
              DirectFake()..peers.add(100002),
            ),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Привет');
      tester.view.viewInsets = const FakeViewPadding(bottom: 270);
      await tester.pumpAndSettle();
      final send = find.byTooltip('Отправить');
      expect(tester.getBottomRight(send).dy, lessThanOrEqualTo(410));
      expect(
        tester.getTopRight(find.byTooltip('Записать голосовое сообщение')).dx,
        lessThanOrEqualTo(tester.getTopLeft(send).dx + .001),
      );
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(groups.posts.single.body, 'Привет');
      expect(tester.takeException(), isNull);
    },
  );
}
