import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/link_service.dart';
import 'package:kitchentable/links.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/outbox.dart';
import 'package:kitchentable/photo_storage.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import '../groups_test.dart' show MemoryGroups;
import '../photo_transfer_test.dart' show MemoryPhotos;
import '../widget_test.dart' show RetryTransport;
import '../support/direct_fake.dart';

class _Links implements LinkService {
  final packets = <Uint8List>[];
  @override
  Future<PreparedLink> prepare(
    LinkContent content, {
    required String id,
    Uint8List? packetBytes,
    int? peer,
    String? group,
    String? replyTo,
  }) async => PreparedLink(
    id,
    Uri(),
    packetBytes ?? Uint8List.fromList([packets.length]),
    content,
  );
  @override
  Future<void> publish(PreparedLink link, PhotoStorage disk) async {
    packets.add(link.bytes);
    if (packets.length == 1) throw TimeoutException('lost ack');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Uploads extends PhotoSync {
  _Uploads(MemoryPhotos disk)
    : super(() async => {}, () => const Stream.empty(), 100001, disk, (_) {});
  final uploaded = <String>[];
  final ready = Completer<void>();
  @override
  Future<void> publishQueued(String id, Map<String, dynamic> job) async {
    uploaded.add(id);
    await ready.future;
  }
}

class _Rejected extends DirectFake {
  @override
  Future<int> sendTo(
    int number,
    String token,
    String text, {
    String? replyTo,
  }) async {
    if (text == 'bad') throw const FormatException('Contact required');
    return super.sendTo(number, token, text, replyTo: replyTo);
  }
}

class _UnstableDisk extends MemoryPhotos {
  bool unavailable = true, full = true;
  @override
  Future<List<String>> keys() async {
    if (unavailable) {
      unavailable = false;
      throw Exception('temporarily unavailable');
    }
    return super.keys();
  }

  @override
  Future<void> write(String key, Uint8List bytes) async {
    if (full) throw Exception('full');
    await super.write(key, bytes);
  }
}

void main() {
  const owner = 100001;
  final queue = outboxProvider(owner);
  Future<void> startEdit(WidgetTester tester, String body) async {
    final menu = find.byTooltip('Действия с сообщением');
    await tester.tap(menu.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Редактировать'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      body,
    );
  }

  testWidgets(
    'a queued edit holds the chat across reconnect and replaces the text in place',
    (tester) async {
      final api = RetryTransport()..tokens.add('ready');
      final disk = MemoryPhotos();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            outboxDiskProvider.overrideWithValue(disk),
          ],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      api.drop();
      await tester.pump();
      for (final body in ['первое', 'следующее']) {
        await tester.enterText(find.byType(TextField), body);
        await tester.pump();
        await tester.tap(find.text('Отправить'));
        await tester.pump();
      }
      await tester.enterText(find.byType(TextField), 'черновик');
      await tester.pump();
      await startEdit(tester, 'первое');
      await tester.enterText(find.byType(TextField), 'исправлено');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(api.rows, isEmpty);
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      expect(api.rows.map((m) => m.text), ['исправлено', 'следующее']);
      expect(disk.files, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'черновик',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('cancel after reconnect sends only the original', (tester) async {
    final api = RetryTransport()..tokens.add('ready');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [directTransportProvider.overrideWithValue(api)],
        child: const MyApp(home: ChatPage(peer: 100002)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpAndSettle();
    api.drop();
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'original');
    await tester.pump();
    await tester.tap(find.text('Отправить'));
    await tester.pump();
    await startEdit(tester, 'original');
    await tester.enterText(find.byType(TextField), 'discard');
    await tester.pump(const Duration(seconds: 3));
    expect(api.rows, isEmpty);
    await tester.tap(find.byTooltip('Отменить редактирование'));
    await tester.pumpAndSettle();
    expect(api.rows.single.text, 'original');
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'a failed local write leaves the draft intact and sends nothing',
    (tester) async {
      final api = DirectFake();
      final disk = _UnstableDisk();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            outboxDiskProvider.overrideWithValue(disk),
          ],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'draft');
      await tester.pump();
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      expect(api.rows, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'draft',
      );
      disk.full = false;
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      expect(api.rows.single.text, 'draft');
      expect(disk.files, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('cancelling an offline document removes both local records', (
    tester,
  ) async {
    final disk = MemoryPhotos();
    final api = RetryTransport();
    final scope = ProviderContainer(
      overrides: [
        directTransportProvider.overrideWithValue(api),
        outboxDiskProvider.overrideWithValue(disk),
        photoStorageProvider.overrideWithValue(disk),
      ],
    );
    addTearDown(scope.dispose);
    scope.read(directChatProvider);
    await tester.pump(const Duration(milliseconds: 10));
    api.drop();
    final out = scope.read(queue.notifier);
    final photos = PhotoSync(
      () async => {},
      () => const Stream.empty(),
      owner,
      disk,
      (_) {},
      queue: (id, data) => out.enqueue(peer: 100002, mediaId: id, media: data),
    );
    addTearDown(photos.dispose);
    final id = await photos.enqueue(
      Uint8List.fromList([1, 2]),
      peer: 100002,
      fileName: 'a.txt',
    );
    expect(disk.files.keys, unorderedEquals(['file-$id', 'queue-$owner-$id']));
    final job = scope.read(queue).single;
    expect(job.file!.name, 'a.txt');
    await out.cancel(job);
    expect(disk.files, isEmpty);
    await tester.pump(const Duration(seconds: 3));
    expect(scope.read(queue), isEmpty);
  });
  testWidgets(
    'restart restores only this account, drops confirmed echoes and preserves replies',
    (tester) async {
      final disk = MemoryPhotos();
      final api = RetryTransport()..tokens.add('ready');
      ProviderContainer start() {
        final scope = ProviderContainer(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            outboxDiskProvider.overrideWithValue(disk),
          ],
        );
        scope.read(directChatProvider);
        return scope;
      }

      final first = start();
      await tester.pump(const Duration(milliseconds: 1));
      api.drop();
      final out = first.read(queue.notifier);
      await out.enqueue(peer: 100002, body: 'already delivered');
      await out.enqueue(peer: 100002, body: 'reply', replyTo: '42');
      final original = first.read(queue);
      expect(out.beginEdit(original.last), isTrue);
      await out.edit(original.last, 'updated reply');
      expect(first.read(queue).last.time, original.last.time);
      expect(disk.files, hasLength(2));
      first.dispose();
      api.rows.add(
        Message(
          1,
          owner,
          'already delivered',
          DateTime.now(),
          recipient: 100002,
          token: original.first.id,
        ),
      );
      final next = start();
      addTearDown(next.dispose);
      next.read(outboxProvider(100099));
      await tester.pump(const Duration(milliseconds: 1));
      expect(api.rows, hasLength(1));
      next.read(queue);
      await tester.pump();
      expect(api.rows.map((m) => m.text), [
        'already delivered',
        'updated reply',
      ]);
      expect(api.rows.last.replyTo, '42');
      expect(api.rows.last.token, original.last.id);
      expect(next.read(queue), isEmpty);
      expect(disk.files, isEmpty);
    },
  );

  testWidgets(
    'link packet survives a lost ack, a file blocks only its own chat',
    (tester) async {
      final disk = MemoryPhotos();
      final api = DirectFake();
      final links = _Links();
      final uploads = _Uploads(disk);
      addTearDown(uploads.dispose);
      final scope = ProviderContainer(
        overrides: [
          directTransportProvider.overrideWithValue(api),
          outboxDiskProvider.overrideWithValue(disk),
          photoStorageProvider.overrideWithValue(disk),
          photoSyncProvider.overrideWithValue(uploads),
          linkServiceProvider.overrideWithValue(links),
        ],
      );
      addTearDown(scope.dispose);
      scope.read(directChatProvider);
      await tester.pump(const Duration(milliseconds: 1));
      final out = scope.read(queue.notifier);
      await out.enqueue(peer: 100002, link: LinkContent('https://example.org'));
      await out.enqueue(
        peer: 100002,
        mediaId: 'file1',
        media: {'fileName': 'a.txt', 'size': 1},
      );
      await out.enqueue(peer: 100002, body: 'after');
      await out.enqueue(peer: 100003, body: 'other');
      await tester.pump();
      expect(api.rows.single.text, 'other');
      expect(uploads.uploaded, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      expect(links.packets, hasLength(2));
      expect(links.packets.last, orderedEquals(links.packets.first));
      expect(uploads.uploaded, ['file1']);
      expect(api.rows, hasLength(1));
      uploads.ready.complete();
      await tester.pump();
      expect(api.rows.last.text, 'after');
      expect(
        disk.files.keys.where(
          (k) => k.startsWith('queue-') || k.startsWith('packet-'),
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'a permanent rejection stays visible without blocking later messages',
    (tester) async {
      final api = _Rejected();
      final disk = MemoryPhotos();
      final scope = ProviderContainer(
        overrides: [
          directTransportProvider.overrideWithValue(api),
          outboxDiskProvider.overrideWithValue(disk),
        ],
      );
      addTearDown(scope.dispose);
      scope.read(directChatProvider);
      await tester.pump(const Duration(milliseconds: 10));
      final out = scope.read(queue.notifier);
      await out.enqueue(peer: 100002, body: 'bad');
      await out.enqueue(peer: 100002, body: 'ok');
      await tester.pump();
      expect(api.rows.single.text, 'ok');
      expect(scope.read(queue).single.failure, isNotNull);
      await out.cancel(scope.read(queue).single);
      expect(disk.files, isEmpty);
    },
  );

  testWidgets(
    'a cached group stays open offline and sends in order after reconnect',
    (tester) async {
      final api = RetryTransport();
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      await groups.create('g', 'Кухня', [100002], 'Я');
      final disk = MemoryPhotos();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            outboxDiskProvider.overrideWithValue(disk),
            groupStoreProvider.overrideWith(
              (ref) =>
                  ref.watch(directChatProvider).connection == Connection.online
                  ? groups
                  : null,
            ),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      api.drop();
      await tester.pumpAndSettle();
      for (final body in ['первое', 'второе']) {
        await tester.enterText(find.byType(TextField), body);
        await tester.pump();
        await tester.tap(find.text('Отправить'));
        await tester.pump();
      }
      expect(find.byIcon(Icons.schedule), findsNWidgets(2));
      expect(groups.posts, isEmpty);
      expect(disk.files, hasLength(2));
      await startEdit(tester, 'первое');
      await tester.enterText(find.byType(TextField), 'правка');
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(groups.posts, isEmpty);
      await tester.tap(find.text('Отправить'));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(groups.posts.map((m) => m.body), ['второе', 'правка']);
      expect(groups.posts.map((p) => p.id).toSet(), hasLength(2));
      expect(find.text('правка'), findsOneWidget);
      expect(find.text('первое'), findsNothing);
      expect(find.byIcon(Icons.schedule), findsNothing);
      expect(disk.files, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a failed queued edit can be retried, links and text share a durable slot',
    (tester) async {
      final api = RetryTransport();
      final disk = _UnstableDisk()
        ..unavailable = false
        ..full = false;
      final scope = ProviderContainer(
        overrides: [
          directTransportProvider.overrideWithValue(api),
          outboxDiskProvider.overrideWithValue(disk),
          photoStorageProvider.overrideWithValue(disk),
        ],
      );
      addTearDown(scope.dispose);
      scope.read(directChatProvider);
      await tester.pump(const Duration(milliseconds: 10));
      api.drop();
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      final out = scope.read(queue.notifier);
      await out.enqueue(
        session: groups.session('g'),
        body: 'draft',
        replyTo: 'post',
      );
      final job = scope.read(queue).single;
      final key = disk.files.keys.single;
      final before = disk.files[key]!;
      expect(out.beginEdit(job), isTrue);
      disk.full = true;
      await expectLater(out.edit(job, 'other'), throwsException);
      expect(disk.files[key], orderedEquals(before));
      expect(scope.read(queue).single.body, 'draft');
      disk.full = false;
      const url = 'https://example.org/a';
      await out.edit(job, url, link: LinkContent(url, preview: false));
      final link = scope.read(queue).single;
      expect(link.id, hasLength(36));
      expect(link.reply, 'post');
      expect(disk.files.keys, unorderedEquals([key, link.localFile]));
      expect(LinkContent.decode(disk.files[link.localFile]!).text, url);
      expect(out.beginEdit(link), isTrue);
      await out.edit(link, 'text');
      final text = scope.read(queue).single;
      expect(text.id, hasLength(20));
      expect(text.body, 'text');
      expect(text.link, isFalse);
      expect(disk.files.keys.single, key);
    },
  );
}
