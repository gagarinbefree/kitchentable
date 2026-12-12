import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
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
      final action = find.byTooltip('Удалить сообщение');
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      await tester.tap(action);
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
