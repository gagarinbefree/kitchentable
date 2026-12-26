import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/contact_invite.dart';
import 'package:kitchentable/profiles.dart';
import 'package:material_ui/material_ui.dart';

import '../support/device_preferences.dart';
import '../support/direct_fake.dart';

void main() {
  testWidgets(
    'add by number checks self and existing contacts before sending',
    (tester) async {
      final direct = DirectFake()..peers.add(100003);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(direct),
            profilePreferencesProvider.overrideWithValue(DevicePreferences()),
          ],
          child: const MaterialApp(home: ContactInvitePage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить по номеру'));
      await tester.pumpAndSettle();
      for (final (number, error) in [
        ('100001', 'Это ваш номер'),
        ('100003', 'Абонент уже в списке'),
        ('0', 'Проверьте номер абонента'),
      ]) {
        await tester.enterText(find.byType(TextField), number);
        await tester.tap(find.text('Отправить заявку'));
        await tester.pumpAndSettle();
        expect(find.text(error), findsOneWidget);
        expect(direct.numberRequests, isEmpty);
      }
      await tester.enterText(find.byType(TextField), '100002');
      await tester.tap(find.text('Отправить заявку'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(direct.numberRequests, [100002]);
      expect(
        find.text('Ожидайте подтверждения администратора'),
        findsOneWidget,
      );
      expect(find.text('Абонент 100002'), findsOneWidget);
      expect(direct.peers, [100003]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('only self name is shared and manual contact labels win', (
    tester,
  ) async {
    final direct = DirectFake()..groupNames[100002] = 'Борис';
    final scope = ProviderContainer(
      overrides: [
        directTransportProvider.overrideWithValue(direct),
        profilePreferencesProvider.overrideWithValue(DevicePreferences()),
        initialProfileNamesProvider.overrideWithValue({
          null: 'Алиса',
          100002: 'Боря',
        }),
      ],
    );
    addTearDown(scope.dispose);
    scope.listen(contactProfileSyncProvider, (_, _) {});
    await tester.pump(Duration.zero);
    expect(scope.read(directChatProvider).connection, Connection.online);
    await scope.read(contactProfileSyncProvider.future);
    expect(direct.sharedProfiles, ['Алиса']);
    expect(scope.read(displayNamesProvider)[100002], 'Боря');
    await scope.read(profileNamesProvider.notifier).save(100002, 'Друг');
    await scope.read(profileNamesProvider.notifier).save(null, 'Аля');
    await scope.read(contactProfileSyncProvider.future);
    expect(direct.sharedProfiles, ['Алиса', 'Аля']);
  });
  testWidgets(
    'names from profiles supersede old QR names in the app and Android calls',
    (tester) async {
      final prefs = DevicePreferences();
      final direct = DirectFake()..groupNames[100002] = 'Борис';
      final scope = ProviderContainer.test(
        overrides: [
          directTransportProvider.overrideWithValue(direct),
          profilePreferencesProvider.overrideWithValue(prefs),
        ],
      );
      await scope.read(qrNamesProvider.notifier).remember(100002, 'Боря');
      final hints = <int, String>{};
      expect(await readProfileNames(prefs, qrNames: hints), isEmpty);
      expect(hints[100002], 'Боря');
      scope.listen(androidContactNamesProvider, (_, _) {});
      await tester.pump(Duration.zero);
      expect(scope.read(directChatProvider).connection, Connection.online);
      await scope.read(androidContactNamesProvider.future);
      expect(scope.read(displayNamesProvider)[100002], 'Борис');
      expect(prefs.values['contactNames'], '{"100002":"Борис"}');
      direct.groupNames[100002] = 'Иван';
      direct.changed();
      await tester.pump();
      await scope.read(androidContactNamesProvider.future);
      expect(scope.read(displayNamesProvider)[100002], 'Иван');
      expect(prefs.values['contactNames'], '{"100002":"Иван"}');
    },
  );
}
