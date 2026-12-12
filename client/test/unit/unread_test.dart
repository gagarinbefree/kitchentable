import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/unread.dart';

Message row(int id, int sender, int recipient) =>
    Message(id, sender, 'text', DateTime(2026), recipient: recipient);

void main() {
  test('deleting the latest message preserves the Android sync time', () {
    final ledger = UnreadLedger();
    final first = row(1, 2, 1);
    final last = Message(2, 2, 'photo', DateTime(2026, 2), recipient: 1);
    ledger.receive([first, last], 1, {2});
    ledger.receive([first], 1, {2});
    expect(ledger.lastSyncedMessageTime, last.time.millisecondsSinceEpoch);
  });
  test(
    'removing a message only subtracts it if it was unread, including offline',
    () {
      final ledger = UnreadLedger();
      ledger.receive([row(1, 2, 1)], 1, {2});
      ledger.receive([row(1, 2, 1), row(2, 2, 1), row(3, 2, 1)], 1, {2});
      final restored = UnreadLedger.decode(ledger.encode());
      restored.receive([row(2, 2, 1), row(3, 2, 1)], 1, {2});
      expect(restored.total, 2);
      restored.receive([row(2, 2, 1)], 1, {2});
      expect(restored.total, 1);
      restored.receive([], 1, {2});
      expect(restored.total, 0);
    },
  );
  test('counts new incoming messages per conversation across restarts', () {
    final ledger = UnreadLedger();
    final history = [row(1, 2, 1)];
    ledger.receive(history, 1, {2, 3});
    expect(ledger.total, 0);
    history.addAll([row(2, 2, 1), row(3, 1, 2), row(4, 3, 1), row(5, 2, 1)]);
    ledger.receive(history, 1, {2, 3});
    ledger.receive(history, 1, {2, 3});
    expect(ledger.total, 3);
    final restored = UnreadLedger.decode(ledger.encode());
    restored.receive(history, 1, {2, 3});
    expect(restored.total, 3);
    restored.showConversation(2);
    expect(restored.total, 1);
    history.add(row(6, 2, 1));
    restored.receive(history, 1, {2, 3});
    expect(restored.total, 1);
    restored.showConversation(null);
    history.add(row(7, 2, 1));
    restored.receive(history, 1, {2, 3});
    expect(restored.total, 2);
    restored.showConversation(3);
    expect(restored.total, 1);
    restored.showConversation(2);
    expect(restored.total, 0);
  });
  test('upgrades a saved unread count with the time covered by inbox sync', () {
    final ledger = UnreadLedger.decode(
      '{"owner":1,"cursor":1,"counts":{"2":1}}',
    );
    var saves = 0;
    ledger.addListener(() => saves++);
    ledger.receive([row(1, 2, 1)], 1, {2});
    expect(saves, 1);
    expect(ledger.total, 1);
    expect(ledger.lastSyncedMessageTime, DateTime(2026).millisecondsSinceEpoch);
    ledger.showConversation(2);
    final restored = UnreadLedger.decode(ledger.encode());
    expect(restored.total, 0);
    expect(restored.lastSyncedMessageTime, ledger.lastSyncedMessageTime);
  });

  test('the returning peer shows only the new unread message', () {
    final ledger = UnreadLedger();
    final messages = <Message>[];
    ledger.receive(messages, 1, {2, 3});
    messages.addAll([row(1, 2, 1), row(2, 3, 1)]);
    ledger.receive(messages, 1, {2, 3});
    final restored = UnreadLedger.decode(ledger.encode());
    restored.receive(messages, 1, {3});
    expect(restored.total, 1);
    messages.add(row(3, 2, 1));
    restored.receive(messages, 1, {2, 3});
    expect(restored.countFor(2), 1);
    restored.receive(messages, 1, {2, 3});
    expect(restored.total, 2);
  });
}
