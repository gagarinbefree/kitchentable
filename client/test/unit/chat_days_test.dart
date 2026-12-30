import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/call_history.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/chat_history_list.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import '../support/direct_fake.dart';

void main() {
  test(
    'inbox selects the most recent call per peer across both directions',
    () async {
      final older = CallEntry(DateTime(2026, 1, 1), false, 'Пропущен');
      final newer = CallEntry(DateTime(2026, 1, 3), false, 'Пропущен');
      final outgoing = CallEntry(DateTime(2026, 1, 2), true, 'Без ответа');
      final incomingCalls = callActivityProvider((
        owner: 100001,
        outgoing: false,
      ));
      final outgoingCalls = callActivityProvider((
        owner: 100001,
        outgoing: true,
      ));
      final scope = ProviderContainer(
        overrides: [
          incomingCalls.overrideWith(
            (ref) => Stream.value({
              100002: [newer, older],
              100003: [older],
            }),
          ),
          outgoingCalls.overrideWith(
            (ref) => Stream.value({
              100002: [outgoing],
              100003: [outgoing],
            }),
          ),
        ],
      );
      addTearDown(scope.dispose);
      final latest = scope.listen(lastCallsProvider(100001), (_, _) {});
      await scope.read(incomingCalls.future);
      await scope.read(outgoingCalls.future);
      expect(latest.read(), {100002: newer, 100003: outgoing});
    },
  );

  test('calendar labels handle January 1 and leap day', () {
    final today = DateTime(2026, 1, 1);
    expect(chatDayLabel(DateTime(2025, 12, 31), today), 'Вчера');
    expect(chatDayLabel(DateTime(2025, 12, 30), today), '30 декабря 2025');
    expect(chatDayLabel(DateTime(2024, 2, 29), DateTime(2024, 3, 1)), 'Вчера');
    expect(
      chatDayLabel(DateTime(2024, 2, 28), DateTime(2024, 3, 1)),
      '28 февраля',
    );
  });

  testWidgets('earlier page moves the heading without duplicating it', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final times = <DateTime?>[null, DateTime.now().toUtc()];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, update) => ChatHistoryList(
              controller: controller,
              itemCount: times.length,
              timeAt: (i) => times[i],
              itemBuilder: (_, i) => Text('Запись $i'),
              earlier: times.length == 2
                  ? TextButton(
                      onPressed: () => update(() => times.add(times.last)),
                      child: const Text('Ранние сообщения'),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Сегодня'), findsOneWidget);
    await tester.tap(find.text('Ранние сообщения'));
    await tester.pumpAndSettle();
    expect(find.text('Сегодня'), findsOneWidget);
    expect(
      tester.getCenter(find.text('Сегодня')).dy,
      lessThan(tester.getCenter(find.text('Запись 2')).dy),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'one heading before the first direct message or call each local day',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final today = DateUtils.dateOnly(DateTime.now());
      final yesterday = DateTime(
        today.year,
        today.month,
        today.day - 1,
        23,
        59,
      );
      final direct = DirectFake()..peers.add(100002);
      direct.rows.addAll([
        Message(1, 100002, 'Давно', DateTime(2020, 7, 5), recipient: 100001),
        Message(2, 100002, 'Вечер', yesterday, recipient: 100001),
        Message(3, 100001, 'Привет', today, recipient: 100002),
        Message(4, 100002, 'Ответ', today, recipient: 100001),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(direct),
            callHistoryProvider((owner: 100001, peer: 100002, outgoing: false))
                .overrideWith(
                  (ref) => AsyncData<List<CallEntry>>([
                    CallEntry(
                      yesterday.subtract(const Duration(minutes: 5)),
                      false,
                      'Пропущен',
                    ),
                  ]),
                ),
          ],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pumpAndSettle();
      final labels = [
        '5 июля 2020',
        'Давно',
        'Вчера',
        'Входящий звонок · Пропущен',
        'Вечер',
        'Сегодня',
        'Привет',
        'Ответ',
      ];
      for (final label in labels) {
        expect(find.text(label), findsOneWidget);
      }
      final y = labels
          .map((label) => tester.getCenter(find.text(label)).dy)
          .toList();
      expect(y, orderedEquals([...y]..sort()));
      expect(tester.getCenter(find.text('Сегодня')).dx, closeTo(180, 1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
