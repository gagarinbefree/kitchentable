import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/firebase_contacts.dart';

void main() {
  test('returns only visible contacts in ascending order', () {
    final rows = [
      {'peer': 42, 'hidden': false, 'groupName': 'Миша'},
      {'peer': 17, 'hidden': true, 'groupName': 'Ира'},
      {'peer': 12, 'hidden': false},
    ];
    final contacts = visibleFirebaseContacts(rows);
    expect(contacts.peers, [12, 42]);
    expect(contacts.groupNames, {42: 'Миша', 17: 'Ира'});
  });

  test('rejects malformed contact entries', () {
    expect(
      () => visibleFirebaseContacts([
        {'peer': '42', 'hidden': false},
      ]),
      throwsFormatException,
    );
  });
}
