import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kitchentable/diagnostics.dart';

void main() {
  test(
    'retry keeps the batch until the authenticated endpoint accepts it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final buffer = DiagnosticBuffer();
      buffer.headers = () async => {'Authorization': 'Bearer private'};
      buffer.add(Incident.sendFailed, error: Exception('confidential'));
      final requests = <http.Request>[];
      await http.runWithClient(
        () async {
          await buffer.flush();
          expect(buffer.batch(), hasLength(1));
          await buffer.flush();
          expect(buffer.batch(), isEmpty);
          await buffer.flush();
        },
        () => MockClient((request) async {
          requests.add(request);
          return http.Response('', requests.length == 1 ? 503 : 204);
        }),
      );
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.url.path, '/photos/diagnostics');
        expect(request.headers['Authorization'], 'Bearer private');
        expect(request.body, isNot(contains('private')));
        expect(request.body, isNot(contains('confidential')));
      }
    },
  );
  test('diagnostics never serializes the error or message contents', () {
    final buffer = DiagnosticBuffer();
    buffer.add(Incident.sendFailed, error: Exception('secret chat text'));
    buffer.add(Incident.sendFailed, error: Exception('retry'));
    final batch = buffer.batch();
    expect(batch, hasLength(1));
    expect(jsonEncode(batch), isNot(contains('secret')));
    expect(jsonEncode(batch), isNot(contains('retry')));
    buffer.add(Incident.connectFailed);
    buffer.sent(batch);
    expect(buffer.batch().single['code'], 'connectFailed');
  });

  test(
    'a stalled transaction is reported without changing its result',
    () async {
      final buffer = DiagnosticBuffer();
      final value = await buffer.transaction(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return 42;
      }, threshold: Duration.zero);
      expect(value, 42);
      expect(buffer.batch().single['code'], 'transactionSlow');
      await expectLater(
        buffer.transaction<int>(() async => throw StateError('sensitive')),
        throwsStateError,
      );
      expect(jsonEncode(buffer.batch()), isNot(contains('sensitive')));
      expect(buffer.batch().last['code'], 'transactionFailed');
    },
  );
}
