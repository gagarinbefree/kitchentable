List<int> visibleFirebaseContacts(Iterable<Map<String, dynamic>> rows) {
  final contacts = <int>[];
  for (final row in rows) {
    final peer = row['peer'];
    final hidden = row['hidden'];
    if (peer is! int || peer <= 0 || hidden is! bool) {
      throw const FormatException('Invalid Firebase contact');
    }
    if (!hidden) contacts.add(peer);
  }
  contacts.sort();
  return contacts;
}
