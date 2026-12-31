import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kitchentable/avatars.dart';
import 'package:kitchentable/avatar_editor.dart';
import 'package:kitchentable/deferred.dart';
import 'package:kitchentable/photo_transfer.dart';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/link_service.dart';
import 'package:kitchentable/link_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/message_cipher.dart';
import 'package:kitchentable/offline.dart';
import 'package:kitchentable/saved_notes.dart';
import 'package:kitchentable/hidden_chats.dart';

import '../support/direct_fake.dart';
import '../photo_transfer_test.dart' show MemoryPhotos;

class _Previews implements LinkService {
  final calls = <Uri>[];
  final covers = [
    for (var i = 0; i < 8; i++)
      img.encodePng(img.Image(width: 8 + i, height: 6)),
  ];

  @override
  Future<Json> preview(Uri uri, {bool choices = false}) async {
    calls.add(uri);
    return {
      'title': 'Habr article',
      'image': base64Encode(covers.first),
      if (choices) 'alternatives': covers.skip(1).map(base64Encode).toList(),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Disconnected extends DirectFake {
  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async =>
      throw Exception('offline');
}

class _Store implements SavedStore {
  final rows = <Json>[];
  final details = <String, dynamic>{};
  final changes = StreamController<void>.broadcast();
  @override
  Stream<List<Json>> notes(int owner, int limit) async* {
    yield rows.toList();
    await for (final _ in changes.stream) {
      yield rows.toList();
    }
  }

  @override
  Stream<Json> profile(int owner) async* {
    yield {...details};
    await for (final _ in changes.stream) {
      yield {...details};
    }
  }

  @override
  Future<void> save(int owner, Json action) async {
    if (action['kind'] == 'savedProfile') {
      details[action['id']] = action['value'];
    } else {
      rows.removeWhere((e) => e['id'] == action['id']);
      if (action['remove'] != true) rows.insert(0, action);
    }
    changes.add(null);
  }
}

void main() {
  testWidgets(
    'Saved Messages selects a Habr cover and restores it without fetching history',
    (tester) async {
      const url = 'https://habr.com/ru/articles/1127206/';
      final store = _Store();
      addTearDown(store.changes.close);
      final previews = _Previews();
      final disk = MemoryPhotos();
      final offline = await OfflineStore.open(disk, 'only-this-installation');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(DirectFake()),
            savedStoreProvider.overrideWithValue(store),
            offlineProvider.overrideWithValue(offline),
            linkServiceProvider.overrideWithValue(previews),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.pump();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Избранное'));
      await tester.enterText(find.byType(TextField), 'Заметка $url');
      await tester.pump(const Duration(milliseconds: 710));
      await tester.pumpAndSettle();
      expect(find.text('1 / 8'), findsOneWidget);
      await tap(find.byTooltip('Предыдущая обложка'));
      expect(find.text('8 / 8'), findsOneWidget);
      await tap(find.text('Отправить'));
      LinkCard card() => tester.widget<LinkCard>(find.byType(LinkCard));
      expect(card().content.image, previews.covers.last);
      expect(card().content.title, 'Habr article');
      expect(store.rows.single['text'], 'Заметка $url');
      final id = store.rows.single['id'] as String;
      expect(store.rows.single.containsKey('image'), isFalse);
      expect(
        disk.files.values.any((v) => latin1.decode(v).contains('habr.com')),
        isFalse,
      );
      expect(await offline.readNoteCard(100002, id), isNull);
      final reopened = await OfflineStore.open(disk, 'only-this-installation');
      expect(
        (await reopened.readNoteCard(100001, id))?['image'],
        base64Encode(previews.covers.last),
      );
      await tap(find.byType(BackButton));
      await tap(find.text('Избранное'));
      expect(card().content.image, previews.covers.last);
      expect(previews.calls, [Uri.parse(url)]);
      await tap(find.byTooltip('Действия с сообщением'));
      await tap(find.text('Редактировать'));
      await tester.pump(const Duration(milliseconds: 710));
      await tester.pumpAndSettle();
      expect(find.text('1 / 8'), findsOneWidget);
      await tap(find.byTooltip('Следующая обложка'));
      await tap(find.text('Отправить'));
      expect(card().content.image, previews.covers.first);
      await tap(find.byTooltip('Действия с сообщением'));
      await tap(find.text('Редактировать'));
      await tester.enterText(find.byType(TextField), 'Только текст');
      await tap(find.text('Отправить'));
      expect(find.byType(LinkCard), findsNothing);
      expect(find.text('Только текст'), findsOneWidget);
      expect(await offline.readNoteCard(100001, id), isNull);
      final count = previews.calls.length;
      await tester.enterText(find.byType(TextField), 'example.org/private');
      await tester.pump(const Duration(seconds: 1));
      expect(previews.calls, hasLength(count));
    },
  );

  testWidgets(
    'saved links open after refresh, editing and reopening the chat',
    (tester) async {
      const channel = MethodChannel('kitchentable/links');
      final opened = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'open');
        opened.add(call.arguments as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const url = 'https://example.org/a?x=2#part';
      final store = _Store();
      addTearDown(store.changes.close);
      final api = DirectFake();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            savedStoreProvider.overrideWithValue(store),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.pump();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Избранное'));
      await tester.enterText(find.byType(TextField), url);
      await tap(find.text('Отправить'));
      expect(store.rows.single['text'], url);
      expect(opened, isEmpty);
      final label = find.text(url, findRichText: true);
      final touch = await tester.startGesture(
        tester.getTopLeft(label) + const Offset(14, 8),
      );
      store.changes.add(null);
      await tester.pump();
      await tester.pump();
      await touch.up();
      await tester.pumpAndSettle();
      expect(opened, [url]);
      await tap(find.text('example.org'));
      expect(opened, [url, url]);

      await tap(find.byTooltip('Действия с сообщением'));
      await tap(find.text('Редактировать'));
      const note = 'См. (example.com/news), www.example.net.';
      await tester.enterText(find.byType(TextField), note);
      await tap(find.text('Отправить'));
      await tap(find.byType(BackButton));
      await tap(find.text('Избранное'));
      expect(find.text('example.org'), findsNothing);
      expect(store.rows.single['text'], note);
      await tap(find.text('example.com'));
      expect(opened.last, 'https://example.com/news');
      expect(api.rows, isEmpty);
      expect(find.byType(LinkCard), findsOneWidget);
    },
  );

  test('private queue, name and icon survive offline restart and stay scoped to the owner', () async {
    final disk = MemoryPhotos();
    final cache = await OfflineStore.open(disk, 'notes');
    cache.capture(const ChatState([], Connection.online, 100001));
    await cache.flush();
    final remote = _Store();
    addTearDown(remote.changes.close);
    Future<ProviderContainer> restart(DirectFake api) async {
      final local = await OfflineStore.open(disk, 'notes');
      return ProviderContainer(
        overrides: [
          offlineProvider.overrideWithValue(local),
          directTransportProvider.overrideWithValue(api),
          savedStoreProvider.overrideWithValue(remote),
        ],
      );
    }

    final first = await restart(_Disconnected());
    final queue = first.read(deferredProvider(100001).notifier);
    await queue.note('a', {'text': 'secret', 'time': 7, 'revision': 0});
    await queue.note('a', {'text': 'edited', 'time': 7, 'revision': 1});
    await queue.savedProfile('name', 'Дневник');
    await queue.savedProfile('photo', base64Encode([1, 2, 3]));
    first.dispose();
    expect(
      disk.files.values.any((v) => latin1.decode(v).contains('secret')),
      isFalse,
    );
    final second = await restart(_Disconnected());
    expect(
      second.read(savedNotesProvider(recentNotes(100001))).single['text'],
      'edited',
    );
    expect(second.read(savedNotesProvider(recentNotes(100002))), isEmpty);
    expect(second.read(savedProfileProvider(100001))['name'], 'Дневник');
    expect(
      await second
          .listen(avatarProvider(AvatarId.saved(100001)).future, (_, _) {})
          .read(),
      [1, 2, 3],
    );
    expect(
      await second
          .listen(avatarProvider(AvatarId.saved(100002)).future, (_, _) {})
          .read(),
      isNull,
    );
    expect(
      await second
          .listen(avatarProvider(AvatarId.user(100001)).future, (_, _) {})
          .read(),
      isNull,
    );
    second.dispose();
    final online = await restart(DirectFake());
    addTearDown(online.dispose);
    for (
      var i = 0;
      i < 200 && online.read(deferredProvider(100001)).isNotEmpty;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(online.read(deferredProvider(100001)), isEmpty);
    expect(remote.rows.single['revision'], 1);
    expect(remote.details['name'], 'Дневник');
    await online
        .read(deferredProvider(100001).notifier)
        .savedProfile('photo', '');
    expect(
      await online
          .listen(avatarProvider(AvatarId.saved(100001)).future, (_, _) {})
          .read(),
      isNull,
    );
  });

  test(
    'private photo upload and publish explicitly target only this account',
    () async {
      final disk = MemoryPhotos();
      final bytes = Uint8List.fromList([1, 2, 3]);
      disk.files['image-a'] = bytes;
      final sent = <String>[];
      final sync = PhotoSync(
        () async => {},
        () => const Stream.empty(),
        12,
        disk,
        (_) {},
        client: MockClient((request) async {
          sent.add(request.method);
          final params = request.url.queryParameters;
          expect(params['saved'], 'true');
          expect(params['peer'], '12');
          expect(params.containsKey('group'), isFalse);
          return request.method == 'PUT'
              ? http.Response('{"offset":3}', 200)
              : http.Response('', 204);
        }),
      );
      addTearDown(sync.dispose);
      await sync.publishQueued('a', {
        'peer': 12,
        'size': 3,
        'sha256': sha256.convert(bytes).toString(),
      });
      expect(sent, ['PUT', 'POST']);
    },
  );
  test('saved messages bind the account key, note ID and revision', () async {
    final key = await X25519().newKeyPair();
    final cipher = MessageCipher(12, key);
    final box = await cipher.sealNote('a', 1, 'Только я', 'b');
    expect(await MessageCipher(12, key).openNote('a', 1, box), {
      'text': 'Только я',
      'reply': 'b',
    });
    await expectLater(cipher.openNote('a', 2, box), throwsA(anything));
    await expectLater(cipher.openNote('c', 1, box), throwsA(anything));
    await expectLater(
      MessageCipher(12, await X25519().newKeyPair()).openNote('a', 1, box),
      throwsA(anything),
    );
  });
  test('offline edits and removals overlay a single copy', () {
    final create = {'kind': 'note', 'id': 'a', 'text': 'one', 'time': 1};
    final edit = {...create, 'text': 'two', 'revision': 1};
    expect(overlayNotes([create], [create, edit]).single['text'], 'two');
    expect(
      overlayNotes(
        [create],
        [
          edit,
          {'kind': 'note', 'id': 'a', 'remove': true},
        ],
      ),
      isEmpty,
    );
  });
  testWidgets('save and edit privately, rename, pin, hide and restore', (
    tester,
  ) async {
    final api = DirectFake();
    final store = _Store();
    addTearDown(store.changes.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          directTransportProvider.overrideWithValue(api),
          savedStoreProvider.overrideWithValue(store),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.pump();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Избранное'));
    await tester.enterText(find.byType(TextField), 'Список покупок');
    await tap(find.text('Отправить'));
    expect(find.text('Список покупок'), findsOneWidget);
    expect(store.rows.single['text'], 'Список покупок');
    expect(api.rows, isEmpty);
    await tap(find.byTooltip('Действия с сообщением'));
    await tap(find.text('Редактировать'));
    await tester.enterText(find.byType(TextField), 'Молоко');
    await tap(find.text('Отправить'));
    expect(store.rows.single['text'], 'Молоко');
    final original = store.rows.single['id'];
    await tap(find.byTooltip('Действия с сообщением'));
    await tap(find.text('Ответить'));
    await tester.enterText(find.byType(TextField), 'Две пачки');
    await tap(find.text('Отправить'));
    expect(store.rows.first['reply'], original);
    await tap(find.byTooltip('Действия с сообщением').first);
    await tap(find.text('Удалить'));
    expect(find.text('Удалить заметку?'), findsOneWidget);
    await tap(find.text('Удалить'));
    expect(store.rows.single['id'], original);
    await tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tap(find.byTooltip('Меню избранного'));
    await tap(find.text('Закрепить'));
    expect(api.pins, ['saved']);
    await tap(find.byTooltip('Меню избранного'));
    await tap(find.text('Настройки чата'));
    await tap(find.text('Изменить фото'));
    final editor = tester.widget<AvatarEditor>(find.byType(AvatarEditor));
    expect(editor.id, AvatarId.saved(100001));
    expect(editor.onSave, isNotNull);
    await tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Дневник');
    await tap(find.text('Сохранить'));
    expect(find.text('Дневник'), findsOneWidget);
    await tap(find.byTooltip('Меню избранного'));
    await tap(find.text('Настройки чата'));
    await tap(find.text('Скрыть из списка'));
    await tap(find.text('Скрыть'));
    expect(find.text('Дневник'), findsNothing);
    expect(api.hidden.containsKey('saved'), isTrue);
    final ctx = tester.element(find.byType(Scaffold).first);
    Navigator.of(ctx)
        .push(MaterialPageRoute<void>(builder: (_) => const HiddenChatsPage()));
    await tester.pumpAndSettle();
    expect(find.text('Дневник'), findsOneWidget);
    await tap(find.byTooltip('Вернуть в список'));
    await tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Молоко'), findsOneWidget);
    await api.hideChat('saved');
    await tester.pumpAndSettle();
    expect(find.text('Дневник'), findsNothing);
    store.rows.insert(0, {
      'id': 'other',
      'text': 'С телефона',
      'time': api.hidden['saved']! + 1,
      'revision': 0,
    });
    store.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('С телефона'), findsOneWidget);
    expect(api.hidden, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
