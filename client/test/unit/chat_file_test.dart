import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kitchentable/chat_file.dart';
import 'package:kitchentable/message_bubble.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../photo_transfer_test.dart' show MemoryPhotos;

// FileReader dispatches native events which cannot run on the widget test's
// fake clock. Test the platform read separately below.
class _PickedDocument extends Fake implements XFile {
  _PickedDocument(this.bytes);
  final Uint8List bytes;
  @override
  String get name => 'План.pdf';
  @override
  Future<int> length() async => bytes.length;
  @override
  Future<Uint8List> readAsBytes() async => bytes;
}

void main() {
  test(
    'selected document retains name and bytes on the current platform',
    () async {
      final bytes = Uint8List.fromList([42, 43]);
      final file = XFile.fromData(bytes, name: 'План.pdf', path: 'План.pdf');
      final info = ChatFile(file.name, await file.length());
      expect(info.name, 'План.pdf');
      expect(info.size, bytes.length);
      expect(await file.readAsBytes(), orderedEquals(bytes));
    },
  );

  test('documents accept 20 MiB and reject invalid names and sizes', () {
    expect(ChatFile('Отчёт за год.pdf', 20 * 1024 * 1024).sizeLabel, '20 МБ');
    for (final name in ['', '..', 'a/b', 'a\\b', 'a\u202eb.pdf', 'я' * 128]) {
      expect(() => ChatFile(name, 5), throwsFormatException);
    }
    for (final size in [0, -1, 20971521]) {
      expect(() => ChatFile('file.zip', size), throwsFormatException);
    }
  });

  testWidgets(
    'paperclip offers photo and file, previews and only sends on confirmation',
    (tester) async {
      final disk = MemoryPhotos();
      final uploads = <Uri>[];
      final bytes = Uint8List.fromList([42, 43]);
      final sync = PhotoSync(
        () async => {},
        () => const Stream.empty(),
        12,
        disk,
        (_) {},
        client: MockClient((req) async {
          uploads.add(req.url);
          if (req.method == 'PUT') {
            expect(req.bodyBytes, bytes);
            return http.Response('{"offset":2}', 200);
          }
          expect(utf8.decode(req.bodyBytes), 'План.pdf');
          return http.Response('', 204);
        }),
      );
      addTearDown(sync.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [photoSyncProvider.overrideWithValue(sync)],
          child: MaterialApp(
            home: Scaffold(
              body: AttachPhoto(
                group: 'room',
                chooseDocument: () async => _PickedDocument(bytes),
              ),
            ),
          ),
        ),
      );
      for (final cancel in [true, false]) {
        await tester.tap(find.byTooltip('Прикрепить'));
        await tester.pumpAndSettle();
        expect(find.text('Фото'), findsOneWidget);
        await tester.tap(find.text('Файл'));
        await tester.pumpAndSettle();
        expect(find.text('План.pdf'), findsOneWidget);
        expect(uploads, isEmpty);
        await tester.tap(find.text(cancel ? 'Отмена' : 'Отправить'));
        await tester.pumpAndSettle();
      }
      expect(uploads, hasLength(2));
      for (final url in uploads) {
        expect(url.queryParameters['group'], 'room');
        expect(url.queryParameters['file'], 'true');
        expect(url.queryParameters.containsKey('fileName'), isFalse);
      }
      expect(disk.files.keys.single, startsWith('file-'));
    },
  );

  test(
    'over-quota rejection is terminal and does not retry in background',
    () async {
      final disk = MemoryPhotos();
      var attempts = 0;
      final failure = Completer<void>();
      final sync = PhotoSync(
        () async => {},
        () => const Stream.empty(),
        12,
        disk,
        (_) {},
        client: MockClient((_) async {
          attempts++;
          return http.Response('', 413);
        }),
      );
      addTearDown(sync.dispose);
      sync.addListener(() {
        if (sync.errors.isNotEmpty && !failure.isCompleted) failure.complete();
      });
      final id = await sync.enqueue(
        Uint8List(5),
        peer: 23,
        fileName: 'too-big.zip',
      );
      await failure.future.timeout(const Duration(seconds: 3));
      expect(sync.errors[id], contains('200 МБ'));
      await sync.run();
      expect(attempts, 1);
      expect(disk.files, isEmpty);
    },
  );

  test('direct file upload resumes and never uses image storage', () async {
    final disk = MemoryPhotos();
    final bytes = Uint8List(524291);
    final done = Completer<void>();
    final offsets = <int>[];
    final sync = PhotoSync(
      () async => {},
      () => const Stream.empty(),
      17,
      disk,
      (_) {},
      client: MockClient((req) async {
        expect(req.url.queryParameters['peer'], '12');
        if (req.method == 'PUT') {
          final offset = int.parse(req.url.queryParameters['offset']!);
          offsets.add(offset);
          return http.Response(
            jsonEncode({'offset': offset == 0 ? 524288 : bytes.length}),
            200,
          );
        }
        done.complete();
        return http.Response('', 204);
      }),
    );
    addTearDown(sync.dispose);
    final id = await sync.enqueue(bytes, peer: 12, fileName: 'data.zip');
    await done.future.timeout(const Duration(seconds: 5));
    expect(offsets, [0, 524288]);
    expect(disk.files['file-$id'], same(bytes));
    await expectLater(
      sync.enqueue(bytes, peer: 12, fileName: 'x', roundSeconds: 1),
      throwsFormatException,
    );
  });

  test(
    'receiver resumes from disk, confirms local copy then purges on recall',
    () async {
      final disk = MemoryPhotos();
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      await disk.write('chunk-item-0', bytes.sublist(0, 2));
      final queue = StreamController<Map<String, Map<String, dynamic>>>();
      final saved = Completer<void>(), removed = Completer<void>();
      final sync = PhotoSync(
        () async => {},
        () => queue.stream,
        17,
        disk,
        (id) {
          if (!disk.files.containsKey('file-item')) removed.complete();
        },
        client: MockClient((req) async {
          if (req.method == 'GET') {
            expect(req.url.queryParameters['offset'], '2');
            expect(req.url.queryParameters['file'], 'true');
            return http.Response.bytes(bytes.sublist(2), 200);
          }
          expect(req.url.path, endsWith('/saved'));
          expect(disk.files['file-item'], bytes);
          if (!saved.isCompleted) saved.complete();
          return http.Response('', 204);
        }),
      );
      addTearDown(sync.dispose);
      addTearDown(queue.close);
      sync.start();
      queue.add({
        'item': {
          'fileName': 'отчёт.xlsx',
          'size': 4,
          'sha256': sha256.convert(bytes).toString(),
        },
      });
      await saved.future.timeout(const Duration(seconds: 4));
      sync.revoke({'item'});
      await removed.future.timeout(const Duration(seconds: 4));
      expect(disk.files, isEmpty);
    },
  );

  testWidgets('expired file has a clear label unless already stored', (
    tester,
  ) async {
    for (final available in [false, true]) {
      final disk = MemoryPhotos();
      if (available) await disk.write('file-id', Uint8List(2048));
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(available),
          overrides: [
            photoSyncProvider.overrideWithValue(null),
            photoStorageProvider.overrideWithValue(disk),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 280,
                child: MessageBubble(
                  text: 'Файл',
                  mine: false,
                  author: 'Саша',
                  status: null,
                  time: DateTime(2020),
                  photoId: 'id',
                  file: ChatFile('Смета.xlsx', 2048),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Смета.xlsx'), findsOneWidget);
      expect(find.textContaining('2 КБ'), findsOneWidget);
      expect(
        find.textContaining('Срок хранения истёк'),
        available ? findsNothing : findsOneWidget,
      );
    }
  });
}
