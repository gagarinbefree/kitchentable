import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/firebase_identity.dart';

void main() {
  test('keeps an existing matching Firebase session', () async {
    await bindSubscriber(
      31,
      currentUid: '31',
      exchange: () async {
        fail('Unexpected token exchange');
      },
    );
  });

  test('binds a fresh installation to the authenticated subscriber', () async {
    await bindSubscriber(42, currentUid: null, exchange: () async => '42');
  });

  test('rejects a Firebase session for a different subscriber', () async {
    await expectLater(
      bindSubscriber(31, currentUid: '42', exchange: () async => '42'),
      throwsA(isA<FormatException>()),
    );
  });
}
