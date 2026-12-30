import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../groups_test.dart' show MemoryGroups, open;
import '../support/direct_fake.dart';

class _NewsStore extends MemoryGroups {
  @override
  Future<void> invite(String id, int peer) async {
    people[peer] = 'Миша';
    changed.add(null);
  }
}

class _NewsReader extends DirectFake {
  @override
  Future<int> myNumber() async => 100002;
}

void main() {
  for (final admin in [false, true]) {
    testWidgets('news is read only except for admin, admin=$admin', (
      tester,
    ) async {
      const id = 'KitchenTableNews0001';
      final groups = _NewsStore();
      addTearDown(groups.changed.close);
      await groups.create(id, 'Новости', [100002], 'Я');
      await groups.send(groups.session(id), 'post', 'Вышла новая версия');
      final direct = admin ? (DirectFake()..peers.add(100002)) : _NewsReader();
      await open(tester, groups, direct: direct);
      await tester.tap(find.text('Новости'));
      await tester.pumpAndSettle();
      expect(find.text('Вышла новая версия'), findsOneWidget);
      expect(find.byType(TextField), admin ? findsOneWidget : findsNothing);
      expect(find.byTooltip('Ответить'), findsNothing);
      expect(find.byTooltip('Групповой видеозвонок'), findsNothing);
      await tester.tap(find.byTooltip('Участники'));
      await tester.pumpAndSettle();
      expect(find.text('Скрыть из списка'), findsOneWidget);
      expect(
        find.byTooltip('Управление группой'),
        admin ? findsOneWidget : findsNothing,
      );
      if (admin) {
        await tester.tap(find.byTooltip('Управление группой'));
        await tester.pumpAndSettle();
        expect(find.text('Добавить абонента'), findsOneWidget);
        expect(find.text('Удалить группу'), findsNothing);
        await tester.tap(find.text('Переименовать'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Анонсы');
        await tester.pump();
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();
        expect(find.text('Анонсы'), findsOneWidget);
        await tester.tap(find.byTooltip('Управление группой'));
        await tester.pumpAndSettle();
        expect(find.text('Удалить группу'), findsNothing);
        await tester.tap(find.text('Изменить фото'));
        await tester.pumpAndSettle();
        expect(find.text('Выбрать фото'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Управление группой'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Добавить абонента'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Миша'));
        await tester.pumpAndSettle();
        expect(groups.people[100002], 'Миша');
        await tester.tap(find.byTooltip('Удалить участника'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Удалить'));
        await tester.pumpAndSettle();
        expect(groups.people.keys, [100001]);
        expect(direct.peers, contains(100002));
      } else {
        expect(direct.peers, isEmpty);
        await tester.tap(find.text('Скрыть из списка'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Скрыть'));
        await tester.pumpAndSettle();
        expect(find.text('Новости'), findsNothing);
        expect(groups.records, hasLength(1));
        await groups.send(groups.session(id), 'next', 'Новая публикация');
        await tester.pumpAndSettle();
        expect(find.text('Новости'), findsOneWidget);
        expect(direct.peers, isEmpty);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
