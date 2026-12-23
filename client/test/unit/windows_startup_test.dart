import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/device_services.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/profiles.dart';

import '../support/device_preferences.dart';

void main() {
  testWidgets(
    'Windows opens the inbox offline and can save the theme without Android services',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final prefs = DevicePreferences();
        expect((await loadUnread(prefs)).total, 0);
        final credential = await installationKey(prefs);
        expect(await prefs.getString(setupKey), '');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              themePreferencesProvider.overrideWithValue(prefs),
              profilePreferencesProvider.overrideWithValue(prefs),
              credentialProvider.overrideWithValue(credential),
            ],
            child: MyApp(home: startupHome(await prefs.getString(setupKey))),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Абоненты'), findsOneWidget);
        expect(find.text('Открыть веб-версию'), findsOneWidget);
        expect(find.text('Получить новый номер'), findsNothing);
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(MyApp)),
        );
        expect(
          scope.read(directChatProvider).connection,
          Connection.unconfigured,
        );
        await tester.tap(find.byTooltip('Настройки'));
        await tester.pumpAndSettle();
        for (final title in [
          'Входящие звонки',
          'Обновления',
          'Подключить устройство',
        ]) {
          expect(find.text(title), findsNothing);
        }
        await tester.tap(find.text('Светлая'));
        await tester.pumpAndSettle();
        expect((await readAppearance(prefs)).isLight, isTrue);
        expect(await prefs.getString(setupKey), '');
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
