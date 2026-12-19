import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/call_history.dart';

void main() {
  final start = DateTime.utc(2026, 12, 1, 12);
  Timestamp after(int seconds) =>
      Timestamp.fromDate(start.add(Duration(seconds: seconds)));

  final call = <String, dynamic>{
    'caller': 1,
    'callee': 2,
    'createdAt': after(0),
    'state': 'ended',
    'endedAt': after(150),
  };
  test('voice history identifies missed and connected calls', () {
    final voice = {...call, 'voice': true};
    expect(
      CallEntry.fromData(voice, 2, start)!.label,
      'Входящий голосовой звонок · Пропущен',
    );
    expect(
      CallEntry.fromData({...voice, 'connectedAt': after(20)}, 1, start)!.label,
      'Исходящий голосовой звонок · 2:10',
    );
  });

  test('both participants see duration from media connection', () {
    final data = {...call, 'acceptedAt': after(10), 'connectedAt': after(25)};
    expect(
      CallEntry.fromData(data, 1, start)!.label,
      'Исходящий звонок · 2:05',
    );
    expect(CallEntry.fromData(data, 2, start)!.label, 'Входящий звонок · 2:05');
  });
  test('missed, explicitly declined and pre-connection calls are distinct', () {
    expect(
      CallEntry.fromData(call, 1, start)!.label,
      'Исходящий звонок · Без ответа',
    );
    expect(
      CallEntry.fromData(call, 2, start)!.label,
      'Входящий звонок · Пропущен',
    );
    expect(
      CallEntry.fromData({...call, 'declined': true}, 2, start)!.label,
      'Входящий звонок · Отклонён',
    );
    expect(
      CallEntry.fromData({...call, 'acceptedAt': after(1)}, 1, start)!.label,
      'Исходящий звонок · Принят',
    );
  });
  test('unanswered abandoned call becomes missed only after ring expiry', () {
    final ringing = {...call, 'state': 'ringing'}..remove('endedAt');
    expect(CallEntry.fromData(ringing, 2, start), isNull);
    expect(
      CallEntry.fromData(ringing, 2, after(45).toDate())!.label,
      'Входящий звонок · Пропущен',
    );
    expect(
      CallEntry.fromData(
        {...ringing, 'state': 'accepted'},
        2,
        after(80).toDate(),
      ),
      isNull,
    );
  });
}
