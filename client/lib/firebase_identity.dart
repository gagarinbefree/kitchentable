Future<void> bindSubscriber(
  int number, {
  required String? currentUid,
  required Future<String?> Function() exchange,
}) async {
  final expected = number.toString();
  if (currentUid == expected) return;
  if (await exchange() != expected) {
    throw const FormatException('Firebase subscriber mismatch');
  }
}
