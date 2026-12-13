import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Metadata comes from the chat and the document being opened, not the packet.
/// A group uses the recipient list at send time, even after membership changes.
final class MessageHeader {
  const MessageHeader.direct({
    required this.sender,
    required int this.recipient,
    required this.id,
    this.replyTo,
  }) : groupId = null;

  const MessageHeader.group({
    required this.sender,
    required String this.groupId,
    required this.id,
    this.replyTo,
  }) : recipient = null;

  final int sender;
  final int? recipient;
  final String? groupId;
  final String id;
  final String? replyTo;

  void _validate(List<int> audience) {
    final peer = recipient;
    if (id.isEmpty ||
        groupId == '' ||
        replyTo == '' ||
        !audience.contains(sender) ||
        audience.first <= 0 ||
        (peer != null &&
            (peer == sender ||
                audience.length != 2 ||
                !audience.contains(peer)))) {
      throw const FormatException('Invalid message header or recipients');
    }
  }

  Uint8List _aad(List<int> audience, int reader) => utf8.encode(
    jsonEncode([
      'KitchenTable/text',
      _version,
      sender,
      recipient,
      groupId,
      id,
      replyTo,
      audience,
      reader,
    ]),
  );
}

const _version = 1;
const _maxTextBytes = 32000;
const _overhead = 24 + 16; // XChaCha20 nonce and Poly1305 tag.
const _maxBoxChars = ((_maxTextBytes + _overhead + 2) ~/ 3) * 4;

/// The caller owns the installation key and destroys it after the last use.
final class MessageCipher {
  MessageCipher(this.number, this._identity);

  final int number;
  final SimpleKeyPair _identity;
  static final _cipher = Xchacha20.poly1305Aead();
  static final _kdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _salt = utf8.encode('KitchenTable/text/v1');

  Future<SimplePublicKey> get publicKey => _identity.extractPublicKey();

  // HKDF separates the history copy from the two directions of each pair.
  Future<SecretKey> _derive(
    int reader,
    int sender,
    SimplePublicKey? peer,
  ) async {
    final local = await publicKey;
    final ownCopy = reader == sender;
    final SecretKey material;
    final List<int> info;
    if (ownCopy) {
      material = SecretKeyData(
        Uint8List.fromList(await _identity.extractPrivateKeyBytes()),
        overwriteWhenDestroyed: true,
      );
      info = [0, ...local.bytes];
    } else {
      if (peer == null ||
          peer.type != KeyPairType.x25519 ||
          peer.bytes.length != 32 ||
          peer == local) {
        throw const FormatException('Invalid X25519 peer key');
      }
      try {
        material = await X25519().sharedSecretKey(
          keyPair: _identity,
          remotePublicKey: peer,
        );
      } on StateError {
        // Web Crypto rejects low-order inputs before returning any bytes.
        if (_identity.hasBeenDestroyed) rethrow;
        throw const FormatException('Invalid key agreement');
      }
      info = number == sender
          ? [1, ...local.bytes, ...peer.bytes]
          : [1, ...peer.bytes, ...local.bytes];
    }
    try {
      // X25519 can return all zeroes for a low-order public key (RFC 7748).
      final bytes = await material.extractBytes();
      if (bytes.fold<int>(0, (bits, byte) => bits | byte) == 0) {
        throw const FormatException('Invalid key agreement');
      }
      return await _kdf.deriveKey(
        secretKey: material,
        nonce: _salt,
        info: info,
      );
    } finally {
      material.destroy();
    }
  }

  /// Include every active peer except the sender. A missing key aborts the
  /// entire send. The sender's history remains readable with only their key.
  Future<Map<String, Object>> encrypt(
    MessageHeader header,
    String text, {
    required Map<int, SimplePublicKey?> recipients,
  }) async {
    final peers = Map.of(recipients);
    if (header.sender != number ||
        peers.containsKey(number) ||
        peers.containsValue(null) ||
        text.trim().isEmpty ||
        text.length > _maxTextBytes) {
      throw const FormatException('Invalid message or missing recipient');
    }
    final audience = [number, ...peers.keys]..sort();
    header._validate(audience);
    final clear = utf8.encode(text);
    final boxes = <String, String>{};
    try {
      if (clear.length > _maxTextBytes) {
        throw const FormatException('Message too large');
      }
      for (final reader in audience) {
        final key = await _derive(reader, number, peers[reader]);
        try {
          final box = await _cipher.encrypt(
            clear,
            secretKey: key,
            nonce: _cipher.newNonce(),
            aad: header._aad(audience, reader),
          );
          boxes['$reader'] = base64Encode(box.concatenation());
        } finally {
          key.destroy();
        }
      }
      return {'v': _version, 'boxes': boxes};
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
  }

  /// Only authenticated bytes reach the UTF-8 decoder. No plaintext fallback.
  Future<String> decrypt(
    MessageHeader header,
    Object? packet, {
    SimplePublicKey? senderKey,
  }) async {
    if (packet is! Map ||
        packet.length != 2 ||
        packet['v'] is! int ||
        packet['v'] != _version ||
        packet['boxes'] is! Map) {
      throw const FormatException('Unknown encrypted message format');
    }
    final boxes = packet['boxes'] as Map;
    final audience = <int>[];
    for (final entry in boxes.entries) {
      final id = entry.key;
      final member = id is String ? int.tryParse(id) : null;
      final value = entry.value;
      if (member == null ||
          '$member' != id ||
          value is! String ||
          value.length > _maxBoxChars) {
        throw const FormatException('Invalid encrypted copy');
      }
      audience.add(member);
    }
    audience.sort();
    header._validate(audience);
    final encoded = boxes['$number'];
    if (encoded is! String) {
      throw const FormatException('No encrypted copy for this installation');
    }
    final bytes = base64Decode(encoded);
    if (bytes.length <= _overhead ||
        bytes.length > _maxTextBytes + _overhead ||
        base64Encode(bytes) != encoded) {
      throw const FormatException('Invalid encrypted copy');
    }
    final box = SecretBox.fromConcatenation(
      bytes,
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    final key = await _derive(number, header.sender, senderKey);
    try {
      final clear = await _cipher.decrypt(
        box,
        secretKey: key,
        aad: header._aad(audience, number),
      );
      return utf8.decode(clear);
    } finally {
      key.destroy();
    }
  }
}
