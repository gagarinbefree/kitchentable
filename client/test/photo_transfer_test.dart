import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kitchentable/photo_storage.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:material_ui/material_ui.dart';

class MemoryPhotos implements PhotoStorage {
  final files = <String, Uint8List>{};
  @override
  Future<Uint8List?> read(String key) async => files[key];
  @override
  Future<void> write(String key, Uint8List bytes) async {
    files[key] = bytes;
  }

  @override
  Future<void> remove(String key) async {
    files.remove(key);
  }

  @override
  Future<List<String>> keys() async => files.keys.toList();
}

void main() {
  test(
    'revocation purges a downloaded image and prevents a queued retry',
    () async {
      final disk = MemoryPhotos();
      for (final key in [
        'image-deleted',
        'part-deleted',
        'out-1-deleted',
        'image-kept',
      ]) {
        await disk.write(key, Uint8List(4));
      }
      final purged = Completer<void>();
      final sync = PhotoSync(
        () async => {},
        () => const Stream.empty(),
        1,
        disk,
        (id) => purged.complete(),
      );
      sync.revoke({'deleted'});
      await purged.future.timeout(const Duration(seconds: 3));
      expect(await disk.keys(), ['image-kept']);
      sync.dispose();
    },
  );
  test('interrupted download resumes; durable bytes survive a lost acknowledgement', () async {
    final bytes = Uint8List.fromList([10, 20, 30, 40]);
    final meta = {'size': 4, 'sha256': sha256.convert(bytes).toString()};
    final disk = MemoryPhotos();
    final offsets = <int>[];
    final acked = Completer<void>();
    var saves = 0;
    Future<void> launch({required bool dropAck}) async {
      final ended = Completer<void>();
      final queue = StreamController<Map<String, Map<String, dynamic>>>();
      final sync = PhotoSync(
        () async => {},
        () => queue.stream,
        1,
        disk,
        (id) => saves++,
        client: MockClient((req) async {
          if (req.method == 'GET') {
            final offset = int.parse(req.url.queryParameters['offset']!);
            offsets.add(offset);
            return http.Response.bytes(bytes.sublist(offset), 200);
          }
          expect(await disk.read('image-photo'), orderedEquals(bytes));
          if (!ended.isCompleted) ended.complete();
          if (!dropAck && !acked.isCompleted) acked.complete();
          return http.Response('', dropAck ? 503 : 204);
        }),
      );
      sync.start();
      queue.add({'photo': meta});
      await ended.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      sync.dispose();
      await queue.close();
    }

    await disk.write('part-photo', bytes.sublist(0, 2));
    await launch(dropAck: true);
    expect(await disk.read('part-photo'), isNull);
    await launch(dropAck: false);
    expect(acked.isCompleted, isTrue);
    expect(offsets, [2]);
    expect(saves, 1);
  });

  test(
    'web binary storage survives closing and reopening the client',
    () async {
      final first = PhotoStorage(), second = PhotoStorage();
      const key = 'test-photo-readback';
      try {
        await first.write(key, Uint8List.fromList([0, 127, 128, 255]));
        expect(await second.read(key), orderedEquals([0, 127, 128, 255]));
        expect(await second.keys(), contains(key));
      } finally {
        await second.remove(key);
      }
    },
    skip: !kIsWeb,
  );

  testWidgets('saved photo gallery opens even when disconnected', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          photoStorageProvider.overrideWithValue(MemoryPhotos()),
          photoSyncProvider.overrideWithValue(null),
        ],
        child: const MaterialApp(home: SavedPhotos()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Пока нет сохранённых фото'), findsOneWidget);
  });
}
