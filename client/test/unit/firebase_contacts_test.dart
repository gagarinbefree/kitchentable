import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/firebase_contacts.dart';

void main() {
  test('returns only visible contacts in ascending order', () {
    final rows = [
      {'peer': 42, 'hidden': false},
      {'peer': 17, 'hidden': true},
      {'peer': 12, 'hidden': false},
    ];
    expect(visibleFirebaseContacts(rows), [12, 42]);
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
