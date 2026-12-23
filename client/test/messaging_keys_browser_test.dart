@TestOn('browser')
library;

import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/messaging_keys.dart';
import 'package:shared_preferences_web/shared_preferences_web.dart';

import 'support/device_login.dart';

void main() {
  // The browser test runner doesn't run Flutter's generated plugin registrant.
  SharedPreferencesAsyncWeb.registerWith(null);
  test(
    'QR login persists the transferred key and profile in a browser',
    verifyDeviceLogin,
  );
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
