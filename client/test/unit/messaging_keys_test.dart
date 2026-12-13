import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/messaging_keys.dart';

Uint8List _hex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

void main() {
  test('X25519 matches RFC 7748 section 6.1 and clears the seed', () async {
    final seed = _hex(
      '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a',
    );
    final pair = await openMessagingKey(
      'installation',
      loadSeed: (_) async => seed,
    );
    addTearDown(pair.destroy);
    expect(seed, everyElement(0));
    expect(
      (await pair.extractPublicKey()).bytes,
      _hex('8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a'),
    );
    final shared = await X25519().sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(
        _hex(
          'de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f',
        ),
        type: KeyPairType.x25519,
      ),
    );
    expect(
      await shared.extractBytes(),
      _hex('4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742'),
    );
  });

  test(
    'storage is scoped to the installation without passing its credential',
    () async {
      final saved = <String, Uint8List>{};
      Future<Uint8List> load(String id) async {
        expect(id, matches(RegExp(r'^[0-9a-f]{64}$')));
        return Uint8List.fromList(
          saved.putIfAbsent(id, () => Uint8List(32)..[7] = saved.length + 1),
        );
      }

      Future<SimplePublicKey> read(String id) async {
        final key = await openMessagingKey(id, loadSeed: load);
        addTearDown(key.destroy);
        return key.extractPublicKey();
      }

      final first = await read('first');
      expect(await read('first'), first);
      expect(await read('second'), isNot(first));
      expect(saved, hasLength(2));
    },
  );

  test('malformed seed fails without silently replacing the key', () async {
    final seed = Uint8List(31)..fillRange(0, 31, 7);
    await expectLater(
      openMessagingKey('device', loadSeed: (_) async => seed),
      throwsStateError,
    );
    expect(seed, everyElement(0));
  });
}
