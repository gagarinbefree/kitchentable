import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/web_notification_settings.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'permission precedes Firebase login and reconnect retries only registration',
    (tester) async {
      var permission = 'default';
      var prompts = 0;
      var online = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WebNotificationSettings(
              configured: true,
              permission: () => permission,
              subscribe: () async {
                prompts++;
                permission = 'granted';
              },
              current: () async => 'subscription',
              save: (value) async {
                if (!online) throw StateError('Offline');
              },
              disable: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сообщения и звонки'));
      await tester.pumpAndSettle();
      expect(prompts, 1);
      expect(find.textContaining('Разрешение получено'), findsOneWidget);
      online = true;
      await tester.tap(find.text('Сообщения и звонки'));
      await tester.pumpAndSettle();
      expect(prompts, 1);
      expect(find.textContaining('Уведомления включены'), findsOneWidget);
    },
  );
}
