import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/firebase_history.dart';

void main() {
  test('reads message participants, text, time and cursor', () {
    final timestamp = Timestamp.fromDate(DateTime.utc(2026, 1, 1));
    final message = firebaseMessage({
      'id': 42,
      'sender': 100001,
      'recipient': 100004,
      'body': 'Привет',
      'replyTo': '00000000000000000017',
      'sentAt': timestamp,
    });
    expect(message.id, 42);
    expect(message.replyTo, '00000000000000000017');
    expect(message.sender, 100001);
    expect(message.recipient, 100004);
    expect(message.text, 'Привет');
    expect(message.time.toUtc(), DateTime.utc(2026, 1, 1));
  });

  test('rejects an invalid timestamp', () {
    expect(
      () => firebaseMessage({
        'id': 42,
        'sender': 1,
        'recipient': 2,
        'body': 'hello',
        'sentAt': 'invalid',
      }),
      throwsFormatException,
    );
  });
}
