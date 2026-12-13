@TestOn('browser')
library;

import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/messaging_keys.dart';

void main() {
  test(
    'concurrent PWA opens share one persisted key per installation',
    () async {
      final id = Random.secure().nextInt(1 << 30).toString();
      Future<SimplePublicKey> read(String installation) async {
        final key = await openMessagingKey(installation);
        addTearDown(key.destroy);
        return key.extractPublicKey();
      }

      final keys = await Future.wait([read(id), read(id), read(id)]);
      expect(keys.toSet(), hasLength(1));
      expect(await read(id), keys.first);
      expect(await read('other-$id'), isNot(keys.first));
    },
  );
}
