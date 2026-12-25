import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/updates.dart';

void main() {
  final release = {
    'tag_name': 'v1.0.10',
    'draft': false,
    'prerelease': false,
    'assets': [
      {
        'name': 'KitchenTable-Android.apk',
        'state': 'uploaded',
        'size': 120,
        'digest': 'sha256:${'a' * 64}',
      },
    ],
  };
  test('only a newer stable release with the published APK is installable', () {
    final update = findUpdate(release, 9)!;
    expect(update.version, '1.0.10');
    expect(findUpdate(release, 10), isNull);
    expect(findUpdate(release, 11), isNull);
    expect(findUpdate({...release, 'prerelease': true}, 9), isNull);
    expect(
      () => findUpdate({...release, 'assets': []}, 9),
      throwsFormatException,
    );
  });
  test('Windows selects only the verified x64 ZIP and compares versions', () {
    final zip = {
      'name': 'KitchenTable-Windows-x64.zip',
      'state': 'uploaded',
      'size': 3000,
      'digest': 'sha256:${'b' * 64}',
    };
    final both = {
      ...release,
      'assets': [...release['assets'] as List, zip],
    };
    final next = findUpdate(both, 9, windows: true)!;
    expect(next.windows, isTrue);
    expect(next.url.path, endsWith('/v1.0.10/KitchenTable-Windows-x64.zip'));
    expect(next.size, 3000);
    expect(next.digest, 'b' * 64);
    expect(findUpdate(both, 10, windows: true), isNull);
    expect(findUpdate(both, 11, windows: true), isNull);
    expect(findUpdate(both, 9)!.url.path, endsWith('.apk'));
    expect(() => findUpdate(release, 9, windows: true), throwsFormatException);
    for (final change in [
      {'digest': 'sha256:bad'},
      {'state': 'new'},
      {'size': 0},
    ]) {
      expect(
        () => findUpdate(
          {
            ...both,
            'assets': [
              {...zip, ...change},
            ],
          },
          9,
          windows: true,
        ),
        throwsFormatException,
      );
    }
  });
  test('version 2 starts above legacy builds and updates monotonically', () {
    final first = findUpdate({...release, 'tag_name': 'v2.0.0'}, 94)!;
    expect(first.version, '2.0.0');
    expect(first.code, 2000000);
    expect(first.url.path, contains('/v2.0.0/'));
    expect(findUpdate({...release, 'tag_name': 'v2.0.0'}, first.code), isNull);
    expect(
      findUpdate({...release, 'tag_name': 'v2.0.1'}, first.code)?.code,
      2000001,
    );
  });
  test('legacy Android bridge updates 1.x once and never downgrades 2.x', () {
    final bridge = {
      ...release,
      'tag_name': 'v1.0.95',
      'assets': [
        {'name': 'KitchenTable-Windows-x64.zip', 'state': 'uploaded'},
        {'name': 'SHA256SUMS.txt', 'state': 'uploaded'},
        ...release['assets'] as List,
      ],
    };
    for (final installed in [1, 63, 92, 94]) {
      final update = findUpdate(bridge, installed)!;
      expect(update.code, 95);
      expect(update.url.path, endsWith('/v1.0.95/KitchenTable-Android.apk'));
    }
    for (final installed in [95, 2000000, 2000001, 2000002]) {
      expect(findUpdate(bridge, installed), isNull);
    }
  });
  test('1.0.x continues past build 95 even when 1.0.95 was named 2.0.2', () {
    final next = {...release, 'tag_name': 'v1.0.96'};
    for (final installed in [63, 94, 95]) {
      final update = findUpdate(next, installed)!;
      expect(update.code, 96);
      expect(update.version, '1.0.96');
      expect(update.url.path, endsWith('/v1.0.96/KitchenTable-Android.apk'));
    }
    expect(findUpdate(next, 96), isNull);
    expect(findUpdate({...release, 'tag_name': 'v1.0.97'}, 96)?.code, 97);
  });
  test('later major versions remain discoverable without a new bridge', () {
    final next = findUpdate({...release, 'tag_name': 'v3.0.0'}, 2000002)!;
    expect(next.code, 3000000);
    expect(next.version, '3.0.0');
    expect(next.url.path, endsWith('/v3.0.0/KitchenTable-Android.apk'));
    for (final tag in ['v0.0.4', 'v02.0.1', 'v2.0.1234567', 'v2101.0.0']) {
      expect(
        () => findUpdate({...release, 'tag_name': tag}, 95),
        throwsFormatException,
      );
    }
  });
  test(
    'only a verified download reaches the installer and cancel stops handoff',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('kitchentable/updates');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final directory = await Directory.systemTemp.createTemp(
        'kt-update-test-',
      );
      final calls = <String>[];
      var active = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'directory' => directory.path,
          'verify' => null,
          'install' => 'installer',
          _ => throw UnsupportedError(call.method),
        };
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await directory.delete(recursive: true);
      });
      final bytes = [1, 2, 3];
      final release = AppRelease(
        10,
        '1.0.10',
        3,
        sha256.convert(bytes).toString(),
      );
      final service = AppUpdates();
      var requests = 0;
      var payload = [3, 2, 1];
      final client = MockClient((request) async {
        expect(request.url, release.url);
        requests++;
        return http.Response.bytes(payload, 200);
      });
      addTearDown(client.close);
      Future<String> install() =>
          service.install(release, client, (_) {}, () => active);
      await expectLater(install(), throwsFormatException);
      expect(calls, ['directory']);
      payload = bytes;
      active = false;
      expect(await install(), 'cancelled');
      expect(calls, ['directory', 'directory']);
      active = true;
      expect(await install(), 'installer');
      expect(calls.sublist(2), ['directory', 'verify', 'install']);
      expect(requests, 2);
    },
  );
}
