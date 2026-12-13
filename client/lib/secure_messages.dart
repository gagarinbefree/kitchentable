import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'message_cipher.dart';

const encryptedPlaceholder = 'Обновите KitchenTable для чтения сообщения';
const unreadableMessage = 'Не удалось расшифровать сообщение';

class MissingMessagingKey implements Exception {
  const MissingMessagingKey(this.number);
  final int number;
}

/// FlutterFire web can replace a Dart exception with a JavaScript wrapper.
/// Preserve the reason for the last failed attempt, without changing retries.
Future<T> encryptedWrite<T, Tx>(
  Future<T> Function(Future<T> Function(Tx)) run,
  Future<T> Function(Tx) write,
) async {
  Exception? failure;
  try {
    return await run((tx) async {
      failure = null;
      try {
        return await write(tx);
      } on Exception catch (error) {
        failure = error;
        rethrow;
      }
    });
  } catch (error, stack) {
    final cause = failure;
    if (cause != null) Error.throwWithStackTrace(cause, stack);
    rethrow;
  }
}

/// Keys are write-once in Firestore. Only successful lookups live for the
/// connection. Failed and missing reads must be retried after a peer upgrades.
final class SecureMessages {
  SecureMessages(this.cipher, this._lookup);

  final MessageCipher cipher;
  final Future<String?> Function(int) _lookup;
  final _keys = <int, Future<SimplePublicKey>>{};

  Future<String> get publicKey async =>
      base64Encode((await cipher.publicKey).bytes);

  Future<SimplePublicKey> _peer(int number) =>
      _keys.putIfAbsent(number, () async {
        try {
          final String? value;
          try {
            value = await Future.sync(() => _lookup(number))
                .timeout(const Duration(seconds: 6));
          } catch (_) {
            // A web SDK error may cross the JS boundary as an opaque object.
            throw MissingMessagingKey(number);
          }
          if (value == null) throw MissingMessagingKey(number);
          final bytes = base64Decode(value);
          if (bytes.length != 32 || base64Encode(bytes) != value) {
            throw const FormatException('Invalid public key');
          }
          return SimplePublicKey(bytes, type: KeyPairType.x25519);
        } catch (_) {
          _keys.remove(number);
          rethrow;
        }
      });

  Future<Map<String, String>> seal(
    MessageHeader header,
    String text,
    Set<int> peers,
  ) async {
    final keys = await Future.wait(
      peers.map((n) async => MapEntry(n, await _peer(n))),
    );
    final packet = await cipher.encrypt(
      header,
      text,
      recipients: Map.fromEntries(keys),
    );
    final encoded = jsonEncode(packet);
    if (encoded.length > 950000) {
      throw const FormatException('Encrypted message too large');
    }
    return {'body': encryptedPlaceholder, 'cipher': encoded};
  }

  Future<String> _open(MessageHeader header, Object? packet) async {
    if (packet is! String || packet.length > 950000) {
      throw const FormatException('Invalid encrypted message');
    }
    return cipher.decrypt(
      header,
      jsonDecode(packet),
      senderKey: header.sender == cipher.number
          ? null
          : await _peer(header.sender),
    );
  }

  Future<String> display(
    MessageHeader header,
    Map<String, dynamic> data,
  ) async {
    if (!data.containsKey('cipher')) return data['body'] as String;
    try {
      return await _open(header, data['cipher']);
    } on Exception {
      return unreadableMessage;
    }
  }
}

/// Select a single representation per message. Only the absence of a local
/// session or an unavailable peer key permits a plaintext send. Cryptographic
/// and validation failures must never retry an existing packet as plaintext.
extension OutgoingMessages on SecureMessages? {
  Future<Map<String, String>> forSend(
    MessageHeader header,
    String text,
    Set<int> peers,
  ) async {
    final secure = this;
    if (secure != null) {
      try {
        return await secure.seal(header, text, peers);
      } on MissingMessagingKey {
        // A missing lookup isn't cached. The next send tries encryption again.
      }
    }
    return {'body': text};
  }

  Future<int> checkRetry(
    Map<String, dynamic> sent,
    int peer,
    String text,
    String? replyTo,
  ) async {
    final id = sent['id'];
    if (id is! int || sent['recipient'] != peer || sent['replyTo'] != replyTo) {
      throw const FormatException('Conflicting message token');
    }
    // A retry must use the original format, even after key availability changes.
    if (sent['plain'] == true && sent['body'] == text) return id;
    final secure = this;
    if (secure == null || sent['plain'] == true) {
      throw const FormatException('Conflicting message token');
    }
    final header = MessageHeader.direct(
      sender: secure.cipher.number,
      recipient: peer,
      id: '$id',
      replyTo: replyTo,
    );
    if (await secure._open(header, sent['body']) != text) {
      throw const FormatException('Conflicting message token');
    }
    return id;
  }

  Future<bool> matches(
    MessageHeader header,
    Map<String, dynamic> data,
    String text,
  ) async {
    if (data['sender'] != header.sender || data['replyTo'] != header.replyTo) {
      return false;
    }
    if (!data.containsKey('cipher')) return data['body'] == text;
    final secure = this;
    return secure != null && await secure._open(header, data['cipher']) == text;
  }
}
