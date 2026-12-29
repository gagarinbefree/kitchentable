import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cryptography/cryptography.dart';

import 'diagnostics.dart';
import 'message_cipher.dart';
import 'messaging_keys.dart';
import 'secure_messages.dart';

/// Scoped to one signed-in transport. No installation credential leaves the device.
final class FirebaseEncryption {
  FirebaseEncryption(this.database, this.number, this.credential);
  final FirebaseFirestore database;
  final int number;
  final String credential;
  SimpleKeyPair? _key;
  Future<SecureMessages>? _ready;
  bool _closed = false;

  DocumentReference<Map<String, dynamic>> _document(int id) =>
      database.collection('messagingKeys').doc('$id');

  Future<SecureMessages> get messages => _ready ??= _publish();

  Future<SecureMessages> _publish() async {
    SimpleKeyPair? pair;
    try {
      pair = await openMessagingKey(
        credential,
        loadSeed: (_) => accountSeed(credential),
      );
      final previous = <int, List<String>>{};
      final secure = SecureMessages(MessageCipher(number, pair), (peer) async {
        final snapshot = await _document(peer)
            .get(const GetOptions(source: Source.server));
        if (!snapshot.exists) return null;
        previous[peer] =
            (snapshot.data()?['previous'] as List?)
                ?.whereType<String>()
                .toList() ??
            [];
        final key = snapshot.data()?['key'];
        return key is String ? key : '';
      }, previous: (peer) => previous[peer] ?? []);
      final value = await secure.publicKey;
      final ref = _document(number);
      await database.monitoredTransaction((tx) async {
        final current = await tx.get(ref);
        if (!current.exists) {
          tx.set(ref, {'key': value});
        } else if (current.data()?['key'] != value) {
          throw const FormatException('Installation key mismatch');
        }
      });
      if (_closed) throw const FormatException('Disconnected');
      _key = pair;
      return secure;
    } catch (_) {
      pair?.destroy();
      _ready = null;
      throw const FormatException('Messaging key unavailable');
    }
  }

  Future<SecureMessages?> forSending() async {
    if (_closed) throw const FormatException('Disconnected');
    try {
      return await messages.timeout(const Duration(seconds: 8));
    } on Exception {
      if (_closed) rethrow;
      return null;
    }
  }

  Future<String> read(MessageHeader header, Map<String, dynamic> data) async {
    if (!data.containsKey('cipher')) return data['body'] as String;
    try {
      return await (await messages).display(header, data);
    } on FormatException {
      return unreadableMessage;
    }
  }

  void close() {
    _closed = true;
    _key?.destroy();
  }
}
