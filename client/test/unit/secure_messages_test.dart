import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/message_cipher.dart';
import 'package:kitchentable/message_edit.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/links.dart';
import 'package:kitchentable/secure_messages.dart';

void main() {
  late SecureMessages alice, bob, carol;
  late Map<int, String> directory;
  const direct = MessageHeader.direct(
    sender: 1,
    recipient: 2,
    id: '42',
    replyTo: '11',
  );
  const group = MessageHeader.group(sender: 1, groupId: 'group', id: 'post');
  const text = 'Секретное сообщение';

  test(
    'preserves missing keys when a web transaction wraps Dart errors',
    () async {
      Future<int> web(Future<int> Function(int) write) async {
        try {
          return await write(42);
        } catch (_) {
          throw Object();
        }
      }

      await expectLater(
        encryptedWrite<int, int>(
          web,
          (_) async => throw const MissingMessagingKey(2),
        ),
        throwsA(
          isA<MissingMessagingKey>().having((e) => e.number, 'number', 2),
        ),
      );
      expect(await encryptedWrite<int, int>(web, (id) async => id), 42);
    },
  );

  setUp(() async {
    directory = {};
    Future<SecureMessages> installation(int number) async {
      final pair = await X25519().newKeyPairFromSeed(
        Uint8List(32)..fillRange(0, 32, number),
      );
      addTearDown(pair.destroy);
      final channel = SecureMessages(
        MessageCipher(number, pair),
        (peer) async => directory[peer],
      );
      directory[number] = await channel.publicKey;
      return channel;
    }

    alice = await installation(1);
    bob = await installation(2);
    carol = await installation(3);
  });

  test('encrypted reply edits retain the header and never downgrade, even for a URL', () async {
    final target = EditTarget.direct(
      Message(
        42,
        1,
        'original',
        DateTime(2026),
        recipient: 2,
        replyTo: '11',
        encrypted: true,
        revision: 3,
      ),
    );
    final encoded = await target.encode(alice, {2}, text, null, null);
    expect(encoded['revision'], 3);
    expect(encoded.containsKey('body'), isFalse);
    expect(await bob.display(direct, encoded), text);
    final link = LinkContent('https://example.org', title: 'Preview');
    final next = await target.encode(alice, {2}, link.text, link, 'new');
    final reopened = await openLink(
      next['link'],
      bob,
      target.header('link/new'),
    );
    expect(reopened.title, 'Preview');
    await expectLater(
      target.encode(null, {2}, text, null, null),
      throwsA(isA<MissingMessagingKey>()),
    );
    await expectLater(
      target.encode(null, {2}, link.text, link, 'new'),
      throwsA(isA<MissingMessagingKey>()),
    );
  });

  test(
    'a link round trips without keys when encryption is unavailable',
    () async {
      final link = LinkContent('https://example.org', preview: false);
      final packet = await sealLink(link, null, group, {2, 3});
      expect(packet.containsKey('cipher'), isFalse);
      final opened = await openLink(packet, null, group);
      expect(opened.text, link.text);
      expect(opened.preview, isFalse);
    },
  );

  test(
    'a recovered sender keeps old messages readable on the peer device',
    () async {
      final before = await alice.seal(direct, text, {2});
      final old = directory[1]!;
      final replacement = await X25519().newKeyPair();
      addTearDown(replacement.destroy);
      final recovered = SecureMessages(
        MessageCipher(1, replacement),
        (id) async => directory[id],
      );
      directory[1] = await recovered.publicKey;
      final reader = SecureMessages(
        bob.cipher,
        (id) async => directory[id],
        previous: (_) => [old],
      );
      expect(await reader.display(direct, before), text);
      expect(await recovered.display(direct, before), unreadableMessage);
      final after = await recovered.seal(direct, 'new', {2});
      expect(await reader.display(direct, after), 'new');
    },
  );

  test('a link and preview are sealed for the entire group', () async {
    final link = LinkContent('Смотри https://example.org', title: 'Title');
    final packet = await sealLink(link, alice, group, {2, 3});
    expect(packet['cipher'], isNotNull);
    expect(jsonEncode(packet), isNot(contains('example.org')));
    for (final receiver in [bob, carol]) {
      expect((await openLink(packet, receiver, group)).text, link.text);
    }
    await expectLater(openLink(packet, bob, direct), throwsException);
  });

  test('encrypted message and retry record contain no cleartext', () async {
    final data = await alice.seal(direct, text, {2});
    expect(data['body'], encryptedPlaceholder);
    expect(jsonEncode(data), isNot(contains(text)));
    expect(await bob.display(direct, data), text);
    expect(await alice.display(direct, data), text);
    final sent = {
      'id': 42,
      'recipient': 2,
      'body': data['cipher'],
      'replyTo': '11',
    };
    expect(await alice.checkRetry(sent, 2, text, '11'), 42);
    for (final conflict in [
      {...sent, 'recipient': 3},
      {...sent, 'replyTo': '12'},
      {...sent, 'id': 43},
      {...sent, 'body': text},
    ]) {
      await expectLater(
        alice.checkRetry(conflict, 2, text, '11'),
        throwsA(isA<Exception>()),
      );
    }
    await expectLater(
      alice.checkRetry(sent, 2, 'другое', '11'),
      throwsFormatException,
    );
  });

  test(
    'either or both keys absent sends plain and upgrades after publication',
    () async {
      final b = directory.remove(2)!;
      final SecureMessages? noKey = null;
      expect(await noKey.forSend(direct, text, {2}), {'body': text});
      expect(await alice.forSend(direct, text, {2}), {'body': text});
      directory[2] = b;
      expect(await noKey.forSend(direct, text, {2}), {'body': text});
      final packet = await alice.forSend(direct, text, {2});
      expect(await bob.display(direct, packet), text);
      expect(packet.containsKey('cipher'), isTrue);
      expect(jsonEncode(packet), isNot(contains(text)));
    },
  );

  test(
    'network failure uses plaintext once and retries the lookup on next send',
    () async {
      var reads = 0;
      final channel = SecureMessages(alice.cipher, (id) async {
        if (++reads == 1) throw TimeoutException('unreachable');
        return directory[id];
      });
      expect(await channel.forSend(direct, text, {2}), {'body': text});
      final next = await channel.forSend(direct, text, {2});
      expect(next.containsKey('cipher'), isTrue);
      expect(await bob.display(direct, next), text);
      expect(reads, 2);
    },
  );

  test(
    'one missing active group key uses a single readable post, then encrypts',
    () async {
      final saved = directory.remove(3)!;
      final plain = await alice.forSend(group, text, {2, 3});
      expect(plain, {'body': text});
      expect(await carol.display(group, plain), text);
      final stored = {...plain, 'sender': 1};
      expect(await alice.matches(group, stored, text), isTrue);
      expect(await alice.matches(group, stored, 'other'), isFalse);
      directory[3] = saved;
      final packet = await alice.forSend(group, text, {2, 3});
      expect(packet.containsKey('cipher'), isTrue);
      expect(await bob.display(group, packet), text);
      expect(await carol.display(group, packet), text);
      expect(await alice.matches(group, stored, text), isTrue);
    },
  );

  test(
    'plaintext retries stay idempotent after an upgrade and validate replies',
    () async {
      final sent = {
        'id': 42,
        'recipient': 2,
        'body': text,
        'plain': true,
        'replyTo': '11',
      };
      final SecureMessages? noKey = null;
      expect(await noKey.checkRetry(sent, 2, text, '11'), 42);
      expect(await alice.checkRetry(sent, 2, text, '11'), 42);
      await expectLater(
        alice.checkRetry(sent, 2, text, '12'),
        throwsFormatException,
      );
      await expectLater(
        alice.checkRetry(sent, 2, 'different', '11'),
        throwsFormatException,
      );
    },
  );

  test(
    'a malformed key or encryption failure is not a network failure',
    () async {
      final invalid = SecureMessages(alice.cipher, (_) async => 'bad');
      await expectLater(
        invalid.forSend(direct, text, {2}),
        throwsFormatException,
      );
      await expectLater(
        alice.forSend(direct, 'x' * 32001, {2}),
        throwsFormatException,
      );
    },
  );

  test(
    'strict cipher excludes pending members and rejects incomplete audiences',
    () async {
      directory.remove(3);
      await expectLater(
        alice.seal(group, text, {2, 3}),
        throwsA(isA<MissingMessagingKey>()),
      );
      final data = await alice.seal(group, text, {2});
      expect(await bob.display(group, data), text);
      expect(await carol.display(group, data), unreadableMessage);
      expect(
        await alice.display(group, await alice.seal(group, text, {})),
        text,
      );
      directory.remove(2);
      final newSession = SecureMessages(
        alice.cipher,
        (id) async => directory[id],
      );
      await expectLater(
        newSession.seal(direct, text, {2}),
        throwsA(isA<MissingMessagingKey>()),
      );
    },
  );

  test(
    'legacy history is readable and damaged packets never use a supplied body',
    () async {
      expect(await bob.display(direct, {'body': 'История'}), 'История');
      final data = await alice.seal(direct, text, {2});
      for (final bad in [null, 'broken', '{}', 1]) {
        expect(
          await bob.display(direct, {'body': 'fake', 'cipher': bad}),
          unreadableMessage,
        );
      }
      expect(await bob.display(group, data), unreadableMessage);
      expect(await bob.display(direct, data), text);
    },
  );

  test(
    'failed key lookups are retried and parallel reads share a lookup',
    () async {
      final data = await alice.seal(group, text, {2, 3});
      final key = directory.remove(1)!;
      var reads = 0;
      final reader = SecureMessages(carol.cipher, (id) async {
        reads++;
        return directory[id];
      });
      expect(await reader.display(group, data), unreadableMessage);
      directory[1] = key;
      expect(
        await Future.wait([
          reader.display(group, data),
          reader.display(group, data),
        ]),
        [text, text],
      );
      expect(reads, 2);
    },
  );
}
