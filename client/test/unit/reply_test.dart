import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/message_bubble.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/spectrum_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../support/direct_fake.dart';

void main() {
  for (final width in [320.0, 800.0]) {
    testWidgets('outgoing message menu follows the right edge at $width', (
      tester,
    ) async {
      for (final body in ['Да', 'Длинное сообщение ' * 6, 'Ответ']) {
        await tester.pumpWidget(
          MaterialApp(
            theme: spectrumBlack,
            home: Scaffold(
              body: SizedBox(
                width: width,
                child: MessageBubble(
                  text: body,
                  author: 'Вы',
                  time: DateTime(2026, 12, 13, 10, 45),
                  mine: true,
                  status: MessageStatus.read,
                  edited: body.length > 10,
                  onDelete: () async {},
                  onEdit: () {},
                  quote: body == 'Ответ'
                      ? const ReplyQuote(body: 'Цитата длиннее самого ответа')
                      : null,
                ),
              ),
            ),
          ),
        );
        final card = find
            .ancestor(of: find.text(body), matching: find.byType(DecoratedBox))
            .first;
        final bounds = tester.getRect(card);
        final menu = tester.getRect(find.byIcon(Icons.more_vert));
        expect(bounds.right - menu.right, 6); // Padding plus the border.
        expect(
          menu.left,
          greaterThanOrEqualTo(
            tester.getRect(find.byIcon(Icons.done_all)).right,
          ),
        );
        if (body == 'Да') expect(bounds.width, lessThan(width * .84));
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('Редактировать'), findsOneWidget);
      expect(find.text('Удалить'), findsOneWidget);
      for (final (label, icon) in const [
        ('Редактировать', Icons.edit_outlined),
        ('Удалить', Icons.delete_outline),
      ]) {
        final item = find.widgetWithText(PopupMenuItem<String>, label);
        final symbol = find.descendant(of: item, matching: find.byIcon(icon));
        expect(symbol, findsOneWidget);
        expect(
          tester.getRect(symbol).right,
          lessThan(tester.getRect(find.text(label)).left),
        );
      }
    });
  }

  for (final mine in [true, false]) {
    for (final reply in [true, false]) {
      testWidgets('five-pixel message insets (mine=$mine, reply=$reply)', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: spectrumBlack,
            home: Scaffold(
              body: MessageBubble(
                text: 'Хорошо',
                author: mine ? 'Вы' : 'Анна',
                time: DateTime(2026, 12, 13, 10, 45),
                mine: mine,
                status: mine ? MessageStatus.read : null,
                onReply: mine ? null : () {},
                onDelete: mine ? () async {} : null,
                quote: reply
                    ? const ReplyQuote(author: 'Саша', body: 'Встречаемся?')
                    : null,
              ),
            ),
          ),
        );
        final text = find.text('Хорошо');
        final quote = find.byType(ReplyQuote);
        final card = find
            .ancestor(of: text, matching: find.byType(DecoratedBox))
            .first;
        final header = find.text(mine ? 'Вы · 10:45' : 'Анна · 10:45');
        final bounds = tester.getRect(card);
        expect(tester.getRect(header).top - bounds.top, 5);
        expect(
          tester.getRect(reply ? quote : text).top -
              tester.getRect(header).bottom,
          5,
        );
        if (reply) {
          expect(
            tester.getRect(find.text('Саша')).top - tester.getRect(quote).top,
            5,
          );
          expect(
            tester.getTopLeft(text).dy - tester.getBottomLeft(quote).dy,
            5,
          );
        }
      });
    }
  }

  testWidgets(
    'a recipient sees their own name above the quote and can reply to the reply',
    (tester) async {
      final api = DirectFake()..peers.add(100002);
      api.rows.addAll([
        Message(
          1,
          100001,
          'Когда?',
          DateTime(2026),
          recipient: 100002,
          documentId: '00000000000000000001',
        ),
        Message(
          2,
          100002,
          'Завтра',
          DateTime(2026),
          recipient: 100001,
          replyTo: '00000000000000000001',
        ),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(api)],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Вы'), findsOneWidget);
      expect(find.text('Когда?'), findsNWidgets(2));
      await tester.tap(find.byTooltip('Ответить'));
      await tester.pumpAndSettle();
      expect(find.text('Завтра'), findsNWidgets(2));
      expect(find.text('Когда?'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'reply to an incoming message, cancel without clearing, send and reopen',
    (tester) async {
      final api = DirectFake()..peers.add(100002);
      api.rows.addAll([
        Message(1, 100002, 'Встречаемся?', DateTime(2026), recipient: 100001),
        Message(2, 100001, 'Моё', DateTime(2026), recipient: 100002),
      ]);
      Future<void> open() async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [directTransportProvider.overrideWithValue(api)],
            child: const MyApp(home: ChatPage(peer: 100002)),
          ),
        );
        await tester.pumpAndSettle();
      }

      await open();
      final reply = find.byTooltip('Ответить');
      expect(reply, findsOneWidget);
      await tester.tap(reply);
      await tester.pumpAndSettle();
      expect(find.text('Встречаемся?'), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'Да');
      await tester.tap(find.byTooltip('Отменить ответ'));
      await tester.pumpAndSettle();
      expect(find.text('Встречаемся?'), findsOneWidget);
      expect(find.text('Да'), findsOneWidget);
      await tester.tap(reply);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Отменить ответ'), findsNothing);
      expect(api.rows.last.text, 'Да');
      expect(api.rows.last.replyTo, '1');
      expect(find.text('Встречаемся?'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
      await open();
      expect(find.text('Встречаемся?'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
      api.rows.removeAt(0);
      await open();
      expect(find.text('Встречаемся?'), findsNothing);
      expect(find.text('Сообщение недоступно'), findsOneWidget);
      expect(find.text('Да'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
