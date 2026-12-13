import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/message_cipher.dart';
import 'package:kitchentable/messaging_keys.dart';

const direct = MessageHeader.direct(
  sender: 100001,
  recipient: 100002,
  id: '42',
  replyTo: '17',
);
const group = MessageHeader.group(
  sender: 100001,
  groupId: 'friends',
  id: 'abc123',
  replyTo: 'photo123',
);
const text = 'Привет 👋';

void main() {
  late MessageCipher alice, bob, carol;
  late SimplePublicKey a, b, c;
  setUp(() async {
    Future<MessageCipher> install(int n) async {
      final pair = await openMessagingKey(
        'device-$n',
        loadSeed: (_) async => Uint8List(32)..fillRange(0, 32, n),
      );
      addTearDown(pair.destroy);
      return MessageCipher(100000 + n, pair);
    }

    alice = await install(1);
    bob = await install(2);
    carol = await install(3);
    a = await alice.publicKey;
    b = await bob.publicKey;
    c = await carol.publicKey;
  });

  test('opens external libsodium + HKDF-SHA256 fixture on both ends', () async {
    // Test-only fixed nonces. Keys from 32 bytes of 0x01 and 0x02.
    const packet = {
      'v': 1,
      'boxes': {
        '100001': 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBxrH7ajXoLM4ZCEOCu2QZ6GtuZ4AhAFW5r7QZlWIHWmwh',
        '100002': 'AgICAgICAgICAgICAgICAgICAgICAgICDoT5mxgD7BCYoHzSFuZMbI2LcoUmCxuzBPR15KoJlqgS',
      },
    };
    expect(await bob.decrypt(direct, packet, senderKey: a), text);
    expect(await alice.decrypt(direct, packet), text);
  });

  test(
    'direct replies round-trip without text and retries use fresh nonces',
    () async {
      final packet = await alice.encrypt(direct, text, recipients: {100002: b});
      final wire = jsonEncode(packet);
      expect(wire, isNot(contains('Привет')));
      final retry = await alice.encrypt(direct, text, recipients: {100002: b});
      final nonces = <String>{};
      for (final message in [packet, retry]) {
        for (final bytes in (message['boxes'] as Map).values) {
          nonces.add(base64Encode(base64Decode(bytes).sublist(0, 24)));
        }
      }
      expect(nonces, hasLength(4));
      expect(await bob.decrypt(direct, jsonDecode(wire), senderKey: a), text);
      expect(await alice.decrypt(direct, retry), text);
      const reverse = MessageHeader.direct(
        sender: 100002,
        recipient: 100001,
        id: '43',
      );
      final response = await bob.encrypt(
        reverse,
        'Да',
        recipients: {100001: a},
      );
      expect(await alice.decrypt(reverse, response, senderKey: b), 'Да');
    },
  );

  test(
    'group replies have one authenticated copy per member including sender',
    () async {
      final packet = await alice.encrypt(
        group,
        text,
        recipients: {100003: c, 100002: b},
      );
      final boxes = packet['boxes'] as Map;
      expect(boxes.keys, unorderedEquals(['100001', '100002', '100003']));
      expect(await alice.decrypt(group, packet), text);
      expect(await bob.decrypt(group, packet, senderKey: a), text);
      expect(await carol.decrypt(group, packet, senderKey: a), text);
      final next = await alice.encrypt(
        group,
        'Новый состав',
        recipients: {100002: b},
      );
      await expectLater(
        carol.decrypt(group, next, senderKey: a),
        throwsFormatException,
      );
      final removed = {
        'v': 1,
        'boxes': {'100001': boxes['100001'], '100002': boxes['100002']},
      };
      await expectLater(
        bob.decrypt(group, removed, senderKey: a),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    },
  );

  test(
    'rejects edits to nonce, ciphertext, tag, key, message, chat and reply',
    () async {
      final packet = await alice.encrypt(group, text, recipients: {100002: b});
      final boxes = Map<String, String>.from(packet['boxes'] as Map);
      final reject = throwsA(isA<SecretBoxAuthenticationError>());
      final bytes = base64Decode(boxes['100002']!);
      for (final offset in [0, 24, bytes.length - 1]) {
        final changed = Uint8List.fromList(bytes);
        changed[offset] ^= 1;
        await expectLater(
          bob.decrypt(group, {
            'v': 1,
            'boxes': {...boxes, '100002': base64Encode(changed)},
          }, senderKey: a),
          reject,
        );
      }
      for (final header in [
        const MessageHeader.group(
          sender: 100001,
          groupId: 'other',
          id: 'abc123',
          replyTo: 'photo123',
        ),
        const MessageHeader.group(
          sender: 100001,
          groupId: 'friends',
          id: 'another',
          replyTo: 'photo123',
        ),
        const MessageHeader.group(
          sender: 100001,
          groupId: 'friends',
          id: 'abc123',
        ),
        direct,
      ]) {
        await expectLater(bob.decrypt(header, packet, senderKey: a), reject);
      }
      await expectLater(bob.decrypt(group, packet, senderKey: c), reject);
    },
  );

  test('accepts exactly 32000 UTF-8 bytes and preserves whitespace', () async {
    final message = '  ${'😀' * 7999}  ';
    final packet = await alice.encrypt(
      direct,
      message,
      recipients: {100002: b},
    );
    expect(await bob.decrypt(direct, packet, senderKey: a), message);
    await expectLater(
      alice.encrypt(direct, '${message}a', recipients: {100002: b}),
      throwsFormatException,
    );
  });

  test('never sends to an incomplete or invalid audience', () async {
    for (final recipients in <Map<int, SimplePublicKey?>>[
      {},
      {100002: null},
      {100003: c},
      {100002: b, 100003: c},
      {100002: SimplePublicKey(Uint8List(32), type: KeyPairType.x25519)},
      {
        100002: SimplePublicKey([
          1,
          ...Uint8List(31),
        ], type: KeyPairType.x25519),
      },
      {100002: SimplePublicKey(b.bytes, type: KeyPairType.ed25519)},
    ]) {
      await expectLater(
        alice.encrypt(direct, text, recipients: recipients),
        throwsFormatException,
      );
    }
    await expectLater(
      alice.encrypt(group, text, recipients: {100002: b, 100003: null}),
      throwsFormatException,
    );
    await expectLater(
      bob.encrypt(group, text, recipients: {100001: a}),
      throwsFormatException,
    );
    await expectLater(
      alice.encrypt(direct, '😀' * 8001, recipients: {100002: b}),
      throwsFormatException,
    );
  });

  test('rejects unknown versions and damaged envelopes without a plaintext fallback', () async {
    final valid = await alice.encrypt(direct, text, recipients: {100002: b});
    for (final bad in <Object?>[
      null,
      text,
      {},
      {...valid, 'v': 2},
      {...valid, 'body': text},
      {
        'v': 1,
        'boxes': {'100001': 'AA==', '100002': '!'},
      },
      {
        'v': 1,
        'boxes': {'100001': 'AA==', '100002': 'AA=='},
      },
      {
        'v': 1,
        'boxes': {'100001': null, '100002': 1234},
      },
    ]) {
      await expectLater(
        bob.decrypt(direct, bad, senderKey: a),
        throwsFormatException,
      );
    }
    await expectLater(bob.decrypt(direct, valid), throwsFormatException);
  });
}
