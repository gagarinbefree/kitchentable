import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/device_access.dart';
import 'package:kitchentable/device_services.dart';
import 'package:kitchentable/device_setup.dart';
import 'package:kitchentable/firebase_transport.dart';
import 'package:material_ui/material_ui.dart';

import 'support/device_preferences.dart';

void main() {
  test('upgrading a registered installation never opens enrollment', () async {
    final previous = 'a' * 64;
    final prefs = DevicePreferences()..values['direct.deviceKey'] = previous;
    expect(await installationKey(prefs), previous);
    expect(await prefs.getString(setupKey), isNull);
  });

  test(
    'pending recovery survives restart and cannot be replaced in a second tab',
    () async {
      final prefs = DevicePreferences();
      final key = await installationKey(prefs);
      final setup = DeviceAccess(FirebaseDirect(key), prefs);
      expect(await prefs.getString(setupKey), '');
      final pending = await setup.start(123456);
      expect(await installationKey(prefs), key);
      expect(await prefs.getString(setupKey), pending);
      expect(jsonDecode(pending)['number'], 123456);
      expect(pending, isNot(contains(key)));
      await expectLater(setup.create(), throwsA(isA<DeviceError>()));
      await setup.update(pending, '');
      await setup.create();
      expect(await prefs.getString(setupKey), isNull);
    },
  );

  testWidgets(
    'first launch offers QR, recovery and a new number without opening the inbox',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: DeviceSetup(initial: '', home: () => const Text('Inbox')),
          ),
        ),
      );
      expect(find.text('Войти по QR-коду'), findsOneWidget);
      expect(find.text('Получить новый номер'), findsOneWidget);
      expect(find.text('Inbox'), findsNothing);
      await tester.tap(find.text('Восстановить номер'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Старые зашифрованные сообщения'),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.text('Запросить восстановление'));
      await tester.pumpAndSettle();
      expect(find.text('Введите номер абонента.'), findsOneWidget);
      await tester.tap(find.text('Назад'));
      await tester.pumpAndSettle();
      expect(find.text('Войти по QR-коду'), findsOneWidget);
    },
  );
}
