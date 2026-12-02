import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/message_receipts.dart';
import 'package:kitchentable/room_transport.dart';

import '../support/direct_fake.dart';

void main() {
  test(
    'refresh includes missed messages once and keeps the subscriber number',
    () async {
      final transport = DirectFake();
      final container = ProviderContainer(
        overrides: [directTransportProvider.overrideWithValue(transport)],
      );
      addTearDown(container.dispose);
      final online = Completer<void>();
      container.listen(directChatProvider, (_, state) {
        if (state.connection == Connection.online && !online.isCompleted) {
          online.complete();
        }
      });
      await online.future;

      transport.rows.add(
        Message(17, 100002, 'hello', DateTime.utc(2026), recipient: 100001),
      );
      final inbox = container.read(directChatProvider.notifier);
      await inbox.refreshInbox();
      await inbox.refreshInbox();
      final state = container.read(directChatProvider);
      expect(state.number, 100001);
      expect(state.messages.map((row) => row.id), [17]);
      expect(transport.recipients, isEmpty);
    },
  );

  test('receipt writer coalesces each direction without losing an advance during a write', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final written = <(int, ReceiptKind)>[];
    final writer = ReceiptWriter((message, kind) async {
      written.add((message.id, kind));
      if (!started.isCompleted) {
        started.complete();
        await release.future;
      }
    });
    addTearDown(writer.dispose);
    Message row(int id) =>
        Message(id, 2, 'reply', DateTime(2026), recipient: 1);
    writer.advance(row(10), ReceiptKind.delivered);
    writer.advance(row(11), ReceiptKind.delivered);
    await started.future;
    writer.advance(row(12), ReceiptKind.delivered);
    writer.advance(row(11), ReceiptKind.delivered);
    writer.advance(row(10), ReceiptKind.read);
    release.complete();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    writer.advance(row(10), ReceiptKind.read);
    await Future<void>.delayed(Duration.zero);
    expect(written, [
      (11, ReceiptKind.delivered),
      (12, ReceiptKind.delivered),
      (10, ReceiptKind.read),
    ]);
  });

  test('direct message decoding keeps the sender, recipient and timestamp', () {
    final message = Message.fromJson({
      'id': 42,
      'sender': 100001,
      'recipient': 100002,
      'body': 'reply',
      'sentAt': '2026-11-26T10:30:00Z',
    });
    expect(message.id, 42);
    expect(message.sender, 100001);
    expect(message.recipient, 100002);
    expect(message.text, 'reply');
    expect(message.time.toUtc(), DateTime.utc(2026, 11, 26, 10, 30));
  });
}
