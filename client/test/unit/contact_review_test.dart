import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/firebase_history.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/profiles.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/unread.dart';
import 'package:material_ui/material_ui.dart';

import '../support/device_preferences.dart';
import '../support/direct_fake.dart';

final requestId = 'c' * 64;

Message card({
  String status = 'pending',
  int recipient = 100001,
  bool expired = false,
}) {
  final time = DateTime.now().subtract(Duration(hours: expired ? 25 : 1));
  return firebaseMessage({
    'sender': 100015,
    'recipient': recipient,
    'id': 42,
    'target': 100020,
    'sentAt': Timestamp.fromDate(time),
    'body': 'Заявка на добавление абонента',
    'kind': 'contactApproval',
    'approvalId': requestId,
    'status': status,
    'requesterLabel': 'Иван (100015)',
    'targetLabel': 'Рина (100020)',
    'expiresAt': Timestamp.fromDate(time.add(const Duration(hours: 24))),
    'revision': status == 'pending' ? 0 : 1,
  });
}

class _Chat extends DirectFake {
  final decisions = <(String, bool)>[];
  final changes = StreamController<MessageRemovals>.broadcast();
  bool fail = false;
  @override
  Stream<MessageRemovals> watchRemovals(int owner) => changes.stream;
  @override
  Future<void> decideApproval(String id, bool approve) async {
    decisions.add((id, approve));
    if (fail) throw const FormatException();
    resolve(approve);
  }

  void resolve(bool approve) {
    rows[0] = card(status: approve ? 'approved' : 'rejected');
    changes.add(const MessageRemovals(edits: {42: 1}));
  }
}

Future<_Chat> _open(WidgetTester tester, {bool expired = false}) async {
  final direct = _Chat()
    ..peers.add(100015)
    ..rows.add(card(expired: expired));
  addTearDown(direct.changes.close);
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
  await tester.tap(find.text('Абонент 100015'));
  await tester.pumpAndSettle();
  return direct;
}

void main() {
  test(
    'a newly linked administrator device highlights only pending requests',
    () {
      final unread = UnreadLedger();
      addTearDown(unread.dispose);
      unread.receive([card()], administratorNumber, {100015});
      expect(unread.countFor(100015), 1);
      unread.showConversation(100015);
      expect(unread.countFor(100015), 0);
      final history = UnreadLedger();
      addTearDown(history.dispose);
      history.receive([], administratorNumber, {100015});
      history.receive([card()], administratorNumber, {100015});
      expect(history.total, 1);
      history.receive(
        [card(status: 'approved')],
        administratorNumber,
        {100015},
      );
      expect(history.total, 0);
    },
  );

  test('ordinary messages and other inboxes never show decision controls', () {
    expect(card(recipient: 100009).review, isNull);
    expect(
      firebaseMessage({
        'id': 1,
        'sender': 100015,
        'recipient': 100001,
        'sentAt': Timestamp.now(),
        'body': 'Заявка на добавление абонента',
      }).review,
      isNull,
    );
  });
  for (final approve in [true, false]) {
    testWidgets('review decision approve=$approve works on a narrow screen', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final direct = await _open(tester);
      expect(find.textContaining('Иван (100015)'), findsOneWidget);
      expect(find.textContaining('Рина (100020)'), findsOneWidget);
      expect(find.textContaining('Осталось'), findsOneWidget);
      await tester.tap(find.text(approve ? 'Подтвердить' : 'Отклонить'));
      await tester.pumpAndSettle();
      expect(direct.decisions, [(requestId, approve)]);
      expect(
        find.text(approve ? 'Добавление подтверждено' : 'Добавление отклонено'),
        findsOneWidget,
      );
      expect(find.text('Подтвердить'), findsNothing);
      expect(find.text('Отклонить'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('another device closes a card after a failed attempt', (
    tester,
  ) async {
    final direct = await _open(tester);
    direct.fail = true;
    await tester.tap(find.text('Подтвердить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Не удалось'), findsOneWidget);
    direct.resolve(false);
    await tester.pumpAndSettle();
    expect(find.text('Добавление отклонено'), findsOneWidget);
    expect(find.text('Подтвердить'), findsNothing);
    expect(find.textContaining('Не удалось'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('expired requests remain in history without actions', (
    tester,
  ) async {
    await _open(tester, expired: true);
    expect(find.text('Время подтверждения истекло'), findsOneWidget);
    expect(find.text('Подтвердить'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
