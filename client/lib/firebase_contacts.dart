import 'room_transport.dart';

ContactDirectory visibleFirebaseContacts(Iterable<Map<String, dynamic>> rows) {
  final contacts = <int>[];
  final groupNames = <int, String>{};
  for (final row in rows) {
    final peer = row['peer'];
    final hidden = row['hidden'];
    if (peer is! int || peer <= 0 || hidden is! bool) {
      throw const FormatException('Invalid Firebase contact');
    }
    if (!hidden || peer == administratorNumber) contacts.add(peer);
    if (row['groupName'] case final String name) {
      if (name.trim().isNotEmpty && name != 'Абонент $peer') {
        groupNames[peer] = name;
      }
    }
  }
  contacts.sort();
  return (peers: contacts, groupNames: groupNames);
}
