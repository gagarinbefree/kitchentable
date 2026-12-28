import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/main.dart';

import 'support/direct_fake.dart';

class RetryTransport extends DirectFake {
  final tokens = <String>[];
  late VoidCallback drop;
  int connections = 0;

  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async {
    connections++;
    drop = onClose;
    await super.connect(onMessage, onClose);
  }

  @override
  Future<int> sendTo(
    int number,
    String token,
    String text, {
    String? replyTo,
  }) async {
    tokens.add(token);
    if (tokens.length == 1) throw Exception('ack lost');
    return super.sendTo(number, token, text, replyTo: replyTo);
  }
}

class SlowTransport extends DirectFake {
  final allowSend = Completer<void>();
  final receipts = StreamController<ReceiptProgress>.broadcast();
  @override
  Stream<ReceiptProgress> watchReceipts(int owner, int peer) => receipts.stream;
  @override
  Future<int> sendTo(
    int number,
    String token,
    String text, {
    String? replyTo,
  }) async {
    await allowSend.future;
    return super.sendTo(number, token, text, replyTo: replyTo);
  }

  bool holdHistory = true;
  @override
  Future<List<Message>> history(int after) async =>
      holdHistory ? [] : super.history(after);
}

void main() {
  testWidgets(
    'a single outgoing bubble advances only on recipient confirmations',
    (tester) async {
      final direct = SlowTransport();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(direct)],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      Finder status(String label) =>
          find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == label);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      await tester.tap(find.text('Отправить'));
      await tester.pump();
      expect(status('Отправляется'), findsOneWidget);
      direct.allowSend.complete();
      await tester.pumpAndSettle();
      expect(find.text('hello'), findsOneWidget);
      expect(status('Отправлено'), findsOneWidget);
      direct.holdHistory = false;
      direct.changed();
      direct.receipts.add(const ReceiptProgress(delivered: 1));
      await tester.pumpAndSettle();
      expect(status('Доставлено'), findsOneWidget);
      final deliveredColor = tester.widget<Icon>(status('Доставлено')).color;
      direct.receipts.add(const ReceiptProgress(delivered: 1, read: 1));
      await tester.pumpAndSettle();
      expect(status('Прочитано'), findsOneWidget);
      expect(
        tester.widget<Icon>(status('Прочитано')).color,
        isNot(deliveredColor),
      );
      expect(find.text('hello'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await direct.receipts.close();
    },
  );
  testWidgets(
    'retry uses the same token; push and reconnect load missing messages',
    (tester) async {
      final direct = RetryTransport();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(direct)],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('На связи'), findsOneWidget);
      final send = find.widgetWithText(FilledButton, 'Отправить');
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      final composer = find.byType(TextField);
      expect(tester.widget<TextField>(composer).maxLength, 2000);
      await tester.enterText(composer, 'Привет!');
      await tester.pump();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
      expect(find.byIcon(Icons.schedule), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(direct.tokens, hasLength(2));
      expect(direct.tokens.first, direct.tokens.last);
      expect(find.text('Привет!'), findsOneWidget);
      direct.drop();
      direct.rows.add(
        Message(2, 100002, 'До встречи', DateTime(2026), recipient: 100001),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(direct.connections, greaterThan(1));
      expect(find.text('До встречи'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'offline drafts stay visible, can be cancelled and drain in order',
    (tester) async {
      final direct = RetryTransport()..tokens.add('ready');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(direct)],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      direct.drop();
      await tester.pump();
      for (final body in ['первое', 'лишнее', 'третье']) {
        await tester.enterText(find.byType(TextField), body);
        await tester.pump();
        await tester.tap(find.text('Отправить'));
        await tester.pump();
      }
      expect(find.byIcon(Icons.schedule), findsNWidgets(3));
      expect(direct.rows, isEmpty);
      await tester.tap(find.byTooltip('Действия с сообщением').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отменить отправку'));
      await tester.pumpAndSettle();
      expect(find.text('лишнее'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(direct.rows.map((m) => m.text), ['первое', 'третье']);
      expect(find.byIcon(Icons.schedule), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
