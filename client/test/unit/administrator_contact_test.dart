import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/firebase_contacts.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/profiles.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import '../support/device_preferences.dart';
import '../support/direct_fake.dart';

class _Subscriber extends DirectFake {
  bool banned = false;
  late VoidCallback disconnect;
  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async {
    if (banned) throw const SubscriberBanned();
    disconnect = onClose;
    await super.connect(onMessage, onClose);
  }

  @override
  Future<int> myNumber() async => 100009;
}

class _Admin extends DirectFake implements AdministratorAccess {
  final blocked = <int>{};
  @override
  Future<String> administratorName() async => 'Юра Админ';

  @override
  Future<bool> moderation(int number, {bool? banned}) async {
    if (banned == true) blocked.add(number);
    if (banned == false) blocked.remove(number);
    return blocked.contains(number);
  }
}

void main() {
  testWidgets('only 100001 has a shield left of the own profile name', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final direct in [_Admin(), _Subscriber()]) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(direct),
            profilePreferencesProvider.overrideWithValue(DevicePreferences()),
            initialProfileNamesProvider.overrideWithValue({null: 'Юра Админ'}),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      final name = find.text('Юра Админ');
      final shield = find.byIcon(Icons.admin_panel_settings_outlined);
      expect(name, findsOneWidget);
      if (direct is _Admin) {
        expect(shield, findsOneWidget);
        expect(
          tester.getRect(shield).right,
          lessThan(tester.getRect(name).left),
        );
        expect(
          tester.getCenter(shield).dy,
          closeTo(tester.getCenter(name).dy, 1),
        );
        expect(
          tester.widget<Icon>(shield).color,
          Theme.of(tester.element(name)).colorScheme.primary,
        );
      } else {
        expect(shield, findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('only the administrator confirms blocking and unblocking', (
    tester,
  ) async {
    final direct = _Admin()..peers.add(100009);
    final prefs = DevicePreferences();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          directTransportProvider.overrideWithValue(direct),
          profilePreferencesProvider.overrideWithValue(prefs),
          initialProfileNamesProvider.overrideWithValue({null: 'Старое имя'}),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(prefs.values['self'], 'Юра Админ');
    expect(direct.sharedProfiles, isEmpty);
    await tester.tap(find.byTooltip('Редактировать имя абонента 100009'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Профиль абонента'));
    await tester.pumpAndSettle();
    expect(find.text('Скрыть из списка'), findsOneWidget);
    for (final action in ['Заблокировать', 'Разблокировать']) {
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(direct.blocked.contains(100009), action == 'Разблокировать');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(action),
        ),
      );
      await tester.pumpAndSettle();
      expect(direct.blocked.contains(100009), action == 'Заблокировать');
    }
    await tester.ensureVisible(find.text('Скрыть из списка'));
    await tester.tap(find.text('Скрыть из списка'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Скрыть'));
    await tester.pumpAndSettle();
    expect(direct.blocked, isEmpty);
    expect(find.text('Абонент 100009'), findsNothing);
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Скрытые чаты'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Вернуть в список'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Абонент 100009'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a ban replaces an open conversation and allows rechecking after unblock',
    (tester) async {
      final direct = _Subscriber()..peers.add(100001);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(direct),
            profilePreferencesProvider.overrideWithValue(DevicePreferences()),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Юра Админ'));
      await tester.pumpAndSettle();
      direct.banned = true;
      direct.disconnect();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Доступ заблокирован администратором'), findsOneWidget);
      expect(find.text('Отправить'), findsNothing);
      direct.banned = false;
      await tester.tap(find.text('Проверить доступ'));
      await tester.pumpAndSettle();
      expect(find.text('Юра Админ'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('a hidden flag from an older app cannot hide the administrator', () {
    final directory = visibleFirebaseContacts([
      {'peer': 100001, 'hidden': true, 'groupName': 'Иван'},
      {'peer': 100003, 'hidden': true},
    ]);
    expect(directory.peers, [100001]);
    expect(directory.groupNames[100001], 'Иван');
  });

  testWidgets(
    'the permanent private contact follows the administrator profile',
    (tester) async {
      final direct = _Subscriber()
        ..peers.add(100001)
        ..groupNames[100001] = 'Юра Админ';
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(direct),
            profilePreferencesProvider.overrideWithValue(DevicePreferences()),
            initialProfileNamesProvider.overrideWithValue({
              100001: 'Старая подпись',
            }),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.admin_panel_settings_outlined), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('Юра Админ')).style?.fontWeight,
        FontWeight.bold,
      );
      expect(find.text('Старая подпись'), findsNothing);
      await tester.tap(find.byTooltip('Профиль администратора'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Профиль абонента'));
      await tester.pumpAndSettle();
      expect(find.text('Номер абонента: 100001'), findsOneWidget);
      expect(find.text('Юра Админ'), findsOneWidget);
      expect(find.text('Скрыть из списка'), findsNothing);
      expect(find.text('Заблокировать'), findsNothing);
      expect(find.text('Сохранить'), findsNothing);
      direct.groupNames[100001] = 'Ваня';
      direct.changed();
      await tester.pumpAndSettle();
      expect(find.text('Ваня'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ваня'));
      await tester.pumpAndSettle();
      expect(find.text('Ваня'), findsOneWidget);
      expect(find.text('Отправить'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
