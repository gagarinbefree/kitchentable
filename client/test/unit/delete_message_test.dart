import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/message_edit.dart';
import 'package:kitchentable/unread.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import '../support/direct_fake.dart';

class LiveDirect extends DirectFake {
  final notices = StreamController<MessageRemovals>.broadcast();
  @override
  Stream<MessageRemovals> watchRemovals(int owner) => notices.stream;
}

void main() {
  testWidgets(
    'edit an older message in place, refresh its quote, and restore the draft',
    (tester) async {
      final api = LiveDirect()..peers.add(100002);
      final time = DateTime(2026);
      api.rows.addAll([
        Message(1, 100001, 'Старый текст', time, recipient: 100002),
        Message(
          2,
          100002,
          'Ответ',
          time.add(const Duration(seconds: 1)),
          recipient: 100001,
          replyTo: '1',
        ),
      ]);
      var saves = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            saveEditProvider.overrideWithValue((target, value, link) async {
              expect(target.id, '1');
              expect(target.revision, 0);
              expect(value, 'Новый текст');
              if (++saves == 1) throw const EditConflict();
              api.rows.first = Message(
                1,
                100001,
                value,
                time,
                recipient: 100002,
                revision: 1,
              );
              api.notices.add(const MessageRemovals(edits: {1: 1}));
            }),
          ],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Старый текст'), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'Черновик');
      await tester.tap(find.byTooltip('Действия с сообщением'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Редактировать'));
      await tester.pumpAndSettle();
      expect(find.text('Редактирование сообщения'), findsOneWidget);
      expect(find.byTooltip('Отменить редактирование'), findsOneWidget);
      expect(find.byTooltip('Прикрепить'), findsNothing);
      final send = find.widgetWithText(FilledButton, 'Отправить');
      await tester.enterText(find.byType(TextField), 'Новый текст');
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.textContaining('Откройте его заново'), findsOneWidget);
      expect(find.text('Новый текст'), findsOneWidget);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Новый текст'), findsNWidgets(2));
      expect(find.text('Старый текст'), findsNothing);
      expect(find.textContaining('изменено'), findsOneWidget);
      expect(find.text('Черновик'), findsOneWidget);
      expect(api.recipients, isEmpty);
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(ChatPage)),
        listen: false,
      );
      expect(scope.read(directChatProvider).messages.map((m) => m.id), [1, 2]);
      expect(scope.read(unreadProvider).total, 0);
      await tester.pumpWidget(const SizedBox());
      await api.notices.close();
    },
  );

  testWidgets(
    'only author gets a delete action, cancel keeps the message, remote removal updates the open chat',
    (tester) async {
      final api = LiveDirect()..peers.add(100002);
      api.rows.addAll([
        Message(1, 100001, 'От меня', DateTime(2026), recipient: 100002),
        Message(2, 100002, 'От собеседника', DateTime(2026), recipient: 100001),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(api)],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.notices.hasListener, isTrue);
      final action = find.byTooltip('Действия с сообщением');
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить у всех'));
      await tester.pumpAndSettle();
      expect(api.deleted, [('1', null)]);
      expect(find.text('От меня'), findsNothing);
      expect(action, findsNothing);
      expect(find.text('От собеседника'), findsOneWidget);
      api.notices.add(const MessageRemovals(direct: {1, 2}));
      await tester.pumpAndSettle();
      expect(find.text('От собеседника'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      unawaited(api.notices.close());
    },
  );
}
