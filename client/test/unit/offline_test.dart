import 'dart:convert';
import 'dart:typed_data';

import 'package:kitchentable/chat_file.dart';
import 'package:kitchentable/deferred.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/message_edit.dart';
import 'package:kitchentable/outbox.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/hidden_chats.dart';
import 'package:kitchentable/inbox_pins.dart';
import 'package:kitchentable/offline.dart';
import 'package:kitchentable/room_transport.dart';

import '../groups_test.dart' show MemoryGroups;
import '../photo_transfer_test.dart' show MemoryPhotos;
import '../support/direct_fake.dart';

Future<void> eventually(bool Function() check) async {
  for (var i = 0; i < 200 && !check(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(check(), isTrue);
}

void main() {
  test(
    'offline pin moves survive restart and merge with other device pins',
    () async {
      final disk = MemoryPhotos();
      final cache = await OfflineStore.open(disk, 'offline-user');
      cache.capture(
        const ChatState([], Connection.online, 100001, [100002, 100003]),
      );
      cache.remember(100001, 'pins', ['chat:100002', 'chat:100003']);
      await cache.flush();
      Future<ProviderContainer> restart(DirectFake direct) async {
        final store = await OfflineStore.open(disk, 'offline-user');
        return ProviderContainer(
          overrides: [
            offlineProvider.overrideWithValue(store),
            directTransportProvider.overrideWithValue(direct),
          ],
        );
      }

      final first = await restart(_Disconnected());
      final pins = first.listen(inboxPinsProvider, (_, _) {});
      expect(pins.read(), ['chat:100002', 'chat:100003']);
      final queue = first.read(deferredProvider(100001).notifier);
      await queue.pin(const PinChange('group:a', true, before: 'chat:100002'));
      await queue.pin(const PinChange('chat:100003', true, before: 'group:a'));
      await queue.pin(const PinChange('group:a', false));
      expect(pins.read(), ['chat:100003', 'chat:100002']);
      first.dispose();
      final restored = await restart(_Disconnected());
      expect(restored.read(inboxPinsProvider), ['chat:100003', 'chat:100002']);
      restored.dispose();
      final direct = DirectFake()
        ..peers.addAll([100002, 100003])
        ..pins = ['chat:100002', 'chat:100003', 'group:b'];
      final online = await restart(direct);
      addTearDown(online.dispose);
      final synced = online.listen(inboxPinsProvider, (_, _) {});
      await eventually(
        () =>
            online.read(deferredProvider(100001)).isEmpty &&
            synced.read().contains('group:b'),
      );
      expect(direct.pins, ['chat:100003', 'chat:100002', 'group:b']);
      expect(synced.read(), direct.pins);
    },
  );

  test('offline restart preserves hidden chats but never hides 100001', () async {
    final disk = MemoryPhotos();
    final cache = await OfflineStore.open(disk, 'offline-user');
    cache.capture(const ChatState([], Connection.online, 100009, [100001, 100002]));
    final session = MemoryGroups().session('kitchen');
    cache.groups(100009).retain([GroupEntry(session.id, session: session)]);
    cache.remember(100009, 'hiddenChats', {
      'chat:100001': 2000000,
      'chat:100002': 2000000,
      'group:kitchen': 2000000,
    });
    await cache.flush();
    final restored = await OfflineStore.open(disk, 'offline-user');
    final scope = ProviderContainer(overrides: [
      offlineProvider.overrideWithValue(restored),
      directTransportProvider.overrideWithValue(_Disconnected()),
    ]);
    addTearDown(scope.dispose);
    final hidden = scope.listen(hiddenChatsProvider, (_, _) {});
    await eventually(() => hidden.read().containsKey('group:kitchen'));
    expect(hidden.read().keys, unorderedEquals(['chat:100002', 'group:kitchen']));
    expect(scope.read(directChatProvider).contacts, [100001, 100002]);
  });

  test('a restarted device reads attachments and restores its outbox without a backend', () async {
    final disk = MemoryPhotos();
    final cache = await OfflineStore.open(disk, 'one');
    final time = DateTime(2026);
    final rows = [
      Message(1, 100002, 'Фото', time, recipient: 100001, photoId: 'a'),
      Message(
        2,
        100002,
        'Кружок',
        time,
        recipient: 100001,
        photoId: 'b',
        roundSeconds: 8,
      ),
      Message(
        3,
        100002,
        'Звук',
        time,
        recipient: 100001,
        photoId: 'c',
        voiceSeconds: 15,
      ),
      Message(
        4,
        100002,
        'Документ',
        time,
        recipient: 100001,
        photoId: 'd',
        file: ChatFile('a.pdf', 3),
      ),
    ];
    cache.capture(ChatState(rows, Connection.online, 100001, [100002]));
    final bytes = Uint8List.fromList([1, 2, 3]);
    for (final key in ['image-a', 'video-b', 'voice-c', 'file-d']) {
      await disk.write(key, bytes);
    }
    await cache.flush();
    Future<ProviderContainer> restart() async {
      final store = await OfflineStore.open(disk, 'one');
      return ProviderContainer(
        overrides: [
          offlineProvider.overrideWithValue(store),
          directTransportProvider.overrideWithValue(_Disconnected()),
          photoStorageProvider.overrideWithValue(disk),
          outboxDiskProvider.overrideWithValue(disk),
        ],
      );
    }

    final first = await restart();
    final queue = outboxProvider(100001);
    await first.read(queue.notifier).enqueue(peer: 100002, body: 'до связи');
    first.dispose();
    final c = await restart();
    addTearDown(c.dispose);
    final messages = c.read(directChatProvider).messages;
    expect(messages.last.file?.name, 'a.pdf');
    expect(
      await c.read(photoBytesProvider(messages[0].photoId!).future),
      bytes,
    );
    expect(
      await c.read(videoBytesProvider(messages[1].photoId!).future),
      bytes,
    );
    expect(
      await c.read(voiceBytesProvider(messages[2].photoId!).future),
      bytes,
    );
    expect(
      await c.read(documentAvailableProvider(messages[3].photoId!).future),
      isTrue,
    );
    c.read(queue);
    await eventually(() => c.read(queue).isNotEmpty);
    expect(c.read(queue).single.body, 'до связи');
    expect(c.read(queue).single.sent, isFalse);
  });

  test('a confirmed ban takes priority over offline history', () async {
    final disk = MemoryPhotos();
    final cache = await OfflineStore.open(disk, 'one');
    cache.capture(const ChatState([], Connection.online, 100001, [100002]));
    await cache.flush();
    cache.capture(const ChatState([], Connection.banned));
    await cache.flush();
    final restored = await OfflineStore.open(disk, 'one');
    expect(restored.initial?.connection, Connection.banned);
    expect(restored.initial?.contacts, isEmpty);
    expect(restored.initial?.number, isNull);
  });

  testWidgets(
    'a saved inbox opens offline, including an unseen group and its messages',
    (tester) async {
      final restart = await tester.runAsync(() async {
        final cache = await OfflineStore.open(MemoryPhotos(), 'offline');
        final groups = MemoryGroups();
        final session = groups.session('one');
        await groups.send(session, 'a', 'старое');
        cache.capture(
          ChatState(
            [Message(1, 100002, 'привет', DateTime(2026), recipient: 100001)],
            Connection.online,
            100001,
            [100002],
            {100002: 'Маша'},
          ),
        );
        final archive = cache.groups(100001);
        archive.entries = [GroupEntry('one', session: session, readId: 'a')];
        archive.details['one'] = (owner: 100001, title: 'Друзья');
        archive.update(session, groups.posts, 40);
        await cache.flush();
        return OfflineStore.open(cache.disk, 'offline');
      });
      expect(restart, isNotNull);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            offlineProvider.overrideWithValue(restart),
            directTransportProvider.overrideWithValue(_Disconnected()),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Идёт подключение...'), findsOneWidget);
      expect(find.text('Маша'), findsOneWidget);
      double y(String title) => tester.getCenter(find.text(title)).dy;
      final scope = ProviderScope.containerOf(
        tester.element(find.text('Друзья')),
      );
      final outbox = scope.read(outboxProvider(100001).notifier);
      await outbox.enqueue(peer: 100002, body: 'Личное');
      await tester.pumpAndSettle();
      expect(y('Маша'), lessThan(y('Друзья')));
      expect(find.text('Личное'), findsOneWidget);
      await outbox.enqueue(
        session: MemoryGroups().session('one'),
        body: 'В группу',
      );
      await tester.pumpAndSettle();
      expect(y('Друзья'), lessThan(y('Маша')));
      expect(find.text('В группу'), findsOneWidget);
      await tester.tap(find.text('Друзья'));
      await tester.pumpAndSettle();
      expect(find.text('старое'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'offline changes survive restart, coalesce votes and replay once',
    () async {
      final disk = MemoryPhotos();
      final cache = await OfflineStore.open(disk, 'first');
      final row = Message(
        1,
        100001,
        'исходное',
        DateTime(2026),
        recipient: 100002,
        revision: 2,
      );
      cache.capture(ChatState([row], Connection.online, 100001, [100002]));
      await cache.flush();
      final offline = await OfflineStore.open(disk, 'first');
      final first = ProviderContainer(
        overrides: [
          offlineProvider.overrideWithValue(offline),
          directTransportProvider.overrideWithValue(_Disconnected()),
        ],
      );
      final queue = first.read(deferredProvider(100001).notifier);
      await queue.react('2', 1);
      await queue.react('2', -1);
      await queue.edit(EditTarget.direct(row), 'изменено', null);
      await queue.delete('3');
      expect(first.read(deferredProvider(100001)).length, 3);
      first.dispose();
      final api = DirectFake()..rows.add(row);
      final edits = <String>[];
      final next = ProviderContainer(
        overrides: [
          offlineProvider.overrideWithValue(
            await OfflineStore.open(disk, 'first'),
          ),
          directTransportProvider.overrideWithValue(api),
          saveEditProvider.overrideWithValue((target, text, link) async {
            expect(target.revision, 2);
            edits.add(text);
          }),
        ],
      );
      addTearDown(next.dispose);
      next.read(deferredProvider(100001));
      await eventually(() => next.read(deferredProvider(100001)).isEmpty);
      expect(api.votes, [('2', null, -1)]);
      expect(api.deleted, [('3', null)]);
      expect(edits, ['изменено']);
      expect(next.read(deferredProvider(100001)), isEmpty);
      expect((await OfflineStore.open(disk, 'first')).pending, isEmpty);
    },
  );
  test(
    'cold start restores only this installation and resumes without duplicates',
    () async {
      final disk = MemoryPhotos();
      final cache = await OfflineStore.open(disk, 'first');
      final api = DirectFake()
        ..peers.add(100002)
        ..groupNames[100002] = 'Маша'
        ..rows.add(
          Message(
            1,
            100002,
            'private text',
            DateTime(2026),
            recipient: 100001,
            voiceSeconds: 7,
            photoId: 'voice',
            token: 'token',
          ),
        );
      ProviderContainer start(OfflineStore store) => ProviderContainer(
        overrides: [
          offlineProvider.overrideWithValue(store),
          directTransportProvider.overrideWithValue(api),
        ],
      );
      final a = start(cache);
      a.read(directChatProvider);
      await eventually(
        () => a.read(directChatProvider).connection == Connection.online,
      );
      expect(a.read(directChatProvider).connection, Connection.online);
      await cache.flush();
      a.dispose();
      for (final key in await disk.keys()) {
        expect(
          utf8.decode((await disk.read(key))!, allowMalformed: true),
          isNot(contains('private text')),
        );
      }
      expect((await OfflineStore.open(disk, 'another')).initial, isNull);
      final b = start(await OfflineStore.open(disk, 'first'));
      addTearDown(b.dispose);
      final restored = b.read(directChatProvider);
      expect(restored.connection, Connection.offline);
      expect(restored.groupNames[100002], 'Маша');
      expect(restored.messages.single.voiceSeconds, 7);
      api.rows.add(
        Message(
          2,
          100001,
          'answer',
          DateTime(2026),
          recipient: 100002,
          replyTo: '1',
        ),
      );
      await eventually(
        () => b.read(directChatProvider).connection == Connection.online,
      );
      expect(b.read(directChatProvider).messages.map((m) => m.id), [1, 2]);
    },
  );

  test(
    'groups retain older pages, exact membership and read cursor after restart',
    () async {
      final disk = MemoryPhotos();
      final cache = await OfflineStore.open(disk, 'key');
      cache.capture(const ChatState([], Connection.online, 100001));
      final groups = MemoryGroups();
      final session = groups.session('one');
      await groups.send(session, 'a', 'старое');
      await groups.send(session, 'b', 'новое', replyTo: 'a');
      final archive = cache.groups(100001);
      archive.entries = [
        GroupEntry(
          session.id,
          session: session,
          readId: 'a',
          readAt: groups.posts.last.sentAt,
        ),
      ];
      archive.details[session.id] = (owner: 100001, title: 'Друзья');
      archive.update(session, groups.posts, 2);
      archive.update(session, groups.posts.take(1).toList(), 1);
      await cache.flush();
      final fresh = (await OfflineStore.open(disk, 'key')).groups(100001);
      expect(fresh.entries.single.session, session);
      expect(fresh.details['one']?.title, 'Друзья');
      expect(fresh.posts[session]!.first.replyTo, 'a');
      expect(fresh.entries.single.hasRead(fresh.posts[session]!.last), isTrue);
      fresh.retain([]);
      expect(fresh.posts, isEmpty);
      expect(cache.groups(100002).entries, isEmpty);
    },
  );
}

class _Disconnected extends DirectFake {
  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async =>
      throw Exception('offline');
}
