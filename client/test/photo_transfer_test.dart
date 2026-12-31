import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/photo_storage.dart';
import 'package:kitchentable/links.dart';
import 'package:kitchentable/link_widgets.dart';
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

class _ReadSync extends PhotoSync {
  _ReadSync()
    : super(
        () async => {},
        () => const Stream.empty(),
        12,
        MemoryPhotos(),
        (_) {},
      );
  final reads = <String>[];
  @override
  Future<void> markLinkRead(String id) async {
    reads.add(id);
  }
}

void main() {
  test('QR history copies encrypted chunks and acknowledges only a verified local copy', () async {
    final old = MemoryPhotos(), fresh = MemoryPhotos();
    const id = '22222222-2222-4222-8222-222222222222';
    const key = 'file-$id';
    final bytes = Uint8List(530000)..last = 79;
    old.files[key] = bytes;
    old.files['chunk-$id-0'] = bytes;
    final chunks = <int, Uint8List>{};
    var ack = false, complete = false;
    final job = <String, dynamic>{'source': 'a', 'target': 'b', 'cursor': ''};
    final seed = Uint8List(32)..first = 8;
    PhotoSync sync(MemoryPhotos storage) => PhotoSync(
      () async => {},
      () => const Stream.empty(),
      12,
      storage,
      (_) {},
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        final offset = int.tryParse(query['offset'] ?? '') ?? 0;
        if (request.method == 'PUT') {
          expect(query['key'], key);
          chunks[offset] = request.bodyBytes;
          if (offset + request.bodyBytes.length == int.parse(query['size']!)) {
            job['item'] = key;
            job['size'] = int.parse(query['size']!);
          }
        } else if (request.method == 'GET') {
          return http.Response.bytes(chunks[offset]!, 200);
        } else if (request.url.path.endsWith('/saved')) {
          expect(fresh.files[key], bytes);
          ack = true;
          job.remove('item');
          job['cursor'] = key;
        } else {
          complete = true;
        }
        return http.Response('', 204);
      }),
    );
    final source = sync(old), target = sync(fresh);
    addTearDown(source.dispose);
    addTearDown(target.dispose);
    Future<Uint8List> load() async => Uint8List.fromList(seed);
    await source.historyStep('pair', 'a', job, load);
    expect(chunks, hasLength(2));
    expect(chunks[0]!.take(80), isNot(bytes.take(80)));
    chunks[0]![50] ^= 1;
    await expectLater(
      target.historyStep('pair', 'b', job, load),
      throwsA(anything),
    );
    expect(fresh.files, isEmpty);
    expect(ack, isFalse);
    chunks[0]![50] ^= 1;
    await target.historyStep('pair', 'b', job, load);
    expect(ack, isTrue);
    await source.historyStep('pair', 'a', job, load);
    expect(complete, isTrue);
  }, timeout: const Timeout(Duration(minutes: 2)));
  for (final inactive in [false, true]) {
    testWidgets(
      'link waits for visibility and focus (inactive during scroll: $inactive)',
      (tester) async {
        final sync = _ReadSync();
        addTearDown(sync.dispose);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              linkContentProvider(
                'item',
              ).overrideWith((_) async => LinkContent('https://example.org')),
              photoSyncProvider.overrideWithValue(sync),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  height: 180,
                  child: ListView(
                    children: const [
                      SizedBox(height: 240),
                      LinkTile('item', mine: false, ink: Colors.black),
                      SizedBox(height: 200),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(LinkCard, skipOffstage: false), findsOneWidget);
        expect(find.byType(LinkCard), findsNothing);
        expect(sync.reads, isEmpty);
        if (inactive) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        await tester.drag(find.byType(ListView), const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(find.byType(LinkCard), findsOneWidget);
        if (inactive) {
          expect(sync.reads, isEmpty);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
        }
        expect(sync.reads, ['item']);
      },
    );
  }

  test(
    'links wait for display after durable storage and use the read endpoint',
    () async {
      final disk = MemoryPhotos();
      final cover = img.encodePng(
        img.Image(
          width: 8,
          height: 6,
          textData: {'Comment': 'x' * (299 * 1024)},
        ),
      );
      final content = LinkContent('https://example.org', image: cover).encode();
      final bytes = utf8.encode(jsonEncode({'data': base64Encode(content)}));
      expect(bytes.length, inInclusiveRange(512 * 1024 + 1, 768 * 1024));
      final saved = Completer<void>();
      final read = Completer<void>();
      final requests = <String>[];
      final queue = StreamController<Map<String, Map<String, dynamic>>>();
      final sync = PhotoSync(
        () async => {},
        () => queue.stream,
        12,
        disk,
        (id) {
          if (!saved.isCompleted) saved.complete();
        },
        decodeLink: (_, data, _) async => LinkContent.decode(
          base64Decode(jsonDecode(utf8.decode(data))['data'] as String),
        ),
        client: MockClient((req) async {
          requests.add(req.url.path);
          if (req.method == 'GET') return http.Response.bytes(bytes, 200);
          if (!read.isCompleted) read.complete();
          return http.Response('', 204);
        }),
      );
      addTearDown(sync.dispose);
      addTearDown(queue.close);
      sync.start();
      await sync.run();
      expect(await disk.read('link-item'), isNull);
      queue.add({
        'item': {
          'size': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
          'link': true,
        },
      });
      await saved.future.timeout(const Duration(seconds: 3));
      expect(await disk.read('link-item'), orderedEquals(content));
      expect(requests, ['/photos/item']);
      await sync.markLinkRead('item');
      await read.future.timeout(const Duration(seconds: 3));
      expect(requests, ['/photos/item', '/photos/item/read']);
    },
  );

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
