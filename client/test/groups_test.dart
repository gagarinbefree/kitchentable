import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/avatars.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/room_transport.dart' show Message, PinChange;
import 'package:kitchentable/main.dart';
import 'package:kitchentable/message_bubble.dart';
import 'package:kitchentable/message_edit.dart';
import 'package:kitchentable/outbox.dart';
import 'package:kitchentable/profiles.dart';
import 'package:kitchentable/queued_bubble.dart';
import 'package:material_ui/material_ui.dart';

import 'support/device_preferences.dart';
import 'support/direct_fake.dart';

class MemoryGroups implements GroupStore {
  GroupSession session(String id) =>
      (id: id, name: 'Я', joinedAt: Timestamp(1, 0));
  final posts = <GroupPost>[];
  @override
  Future<int> unread(UnreadRange range) async => 0;
  @override
  Future<void> markRead(GroupSession s, GroupPost post) async {}
  @override
  Stream<GroupPost?> source(GroupSession s, String id) => history(
    s,
    posts.length,
  ).map((page) => page.where((p) => p.id == id).firstOrNull);

  @override
  Future<void> send(
    GroupSession s,
    String id,
    String body, {
    String? replyTo,
  }) async {
    posts.insert(0, (
      id: id,
      sender: 100001,
      author: s.name,
      body: body,
      photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
      replyTo: replyTo,
      reactions: const <int, int>{},
      revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
      sentAt: Timestamp.now(),
    ));
    changed.add(null);
  }

  @override
  Stream<List<GroupPost>> history(GroupSession s, int limit) async* {
    yield posts.take(limit).toList();
    await for (final _ in changed.stream) {
      yield posts.take(limit).toList();
    }
  }

  final records = <GroupEntry>[];
  final titles = <String, String>{};
  final changed = StreamController<void>.broadcast();
  List<int>? guests;
  String? author;
  bool failNextResponse = false;

  @override
  String newId() => 'testGroup';
  @override
  Stream<List<GroupEntry>> entries() async* {
    yield records.toList();
    await for (final _ in changed.stream) {
      yield records.toList();
    }
  }

  @override
  Stream<GroupDetails?> details(String id) async* {
    GroupDetails? current() =>
        titles[id] == null ? null : (title: titles[id]!, owner: ownerNumber);
    yield current();
    await for (final _ in changed.stream) {
      yield current();
    }
  }

  int ownerNumber = 100001;
  final people = <int, String?>{100001: 'Я'};
  @override
  Stream<Map<int, String?>> roster(String id, {required bool owner}) async* {
    yield Map.of(people);
    await for (final _ in changed.stream) {
      yield Map.of(people);
    }
  }

  @override
  Future<void> invite(String id, int peer) async {
    people[peer] = null;
    changed.add(null);
  }

  @override
  Future<void> removeMember(
    String id,
    int peer, {
    required bool pending,
  }) async {
    people.remove(peer);
    changed.add(null);
  }

  @override
  Future<void> rename(String id, String title) async {
    titles[id] = title;
    changed.add(null);
  }

  @override
  Future<void> deleteGroup(String id) async {
    records.removeWhere((e) => e.id == id);
    titles.remove(id);
    changed.add(null);
  }

  @override
  Future<void> create(
    String id,
    String title,
    List<int> invited,
    String name,
  ) async {
    guests = invited;
    author = name;
    titles[id] = title;
    records.add(GroupEntry(id, session: session(id)));
    changed.add(null);
  }

  @override
  Future<void> respond(GroupEntry entry, {String? name}) async {
    if (failNextResponse) {
      failNextResponse = false;
      throw const FormatException('Connection interrupted');
    }
    records.remove(entry);
    if (name != null) {
      records.add(GroupEntry(entry.id, session: session(entry.id)));
    }
    changed.add(null);
  }
}

class RetryingReadGroups extends MemoryGroups {
  int attempts = 0;
  @override
  Future<int> unread(UnreadRange range) async =>
      range.sinceId == range.endId ? 0 : 1;
  @override
  Future<void> markRead(GroupSession s, GroupPost post) async {
    if (++attempts == 1) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
    records[0] = GroupEntry(
      s.id,
      session: s,
      readId: post.id,
      readAt: post.sentAt,
    );
    changed.add(null);
  }
}

Future<void> open(
  WidgetTester tester,
  MemoryGroups groups, {
  DevicePreferences? prefs,
  DirectFake? direct,
  SaveEdit? saveEdit,
  Set<AvatarId> photos = const {},
}) async {
  final jpeg = photos.isEmpty
      ? null
      : img.encodeJpg(img.Image(width: 8, height: 8));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        for (final id in photos)
          avatarProvider(id).overrideWith((_) => Stream.value(jpeg)),
        directTransportProvider.overrideWithValue(
          direct ?? (DirectFake()..peers.addAll([100002, 100003])),
        ),
        if (prefs != null) profilePreferencesProvider.overrideWithValue(prefs),
        groupStoreProvider.overrideWithValue(groups),
        if (saveEdit != null) saveEditProvider.overrideWithValue(saveEdit),
        initialProfileNamesProvider.overrideWithValue({
          null: 'Я',
          100002: 'Миша',
        }),
      ],
      child: const MyApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'recent messages mix groups and chats, deletion and hiding restore order',
    (tester) async {
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      await groups.create('g', 'Кухня', [100002], 'Я');
      await groups.send(groups.session('g'), 'a', 'Новое');
      final at = groups.posts.first.sentAt!.toDate();
      final direct = DirectFake()
        ..peers.addAll([100002, 100003])
        ..rows.add(
          Message(
            1,
            100002,
            'Фото',
            at.subtract(const Duration(minutes: 1)),
            recipient: 100001,
            photoId: 'pic',
          ),
        );
      await open(tester, groups, direct: direct);
      double y(String text) => tester.getCenter(find.text(text)).dy;
      expect(y('Кухня'), lessThan(y('Миша')));
      expect(y('Миша'), lessThan(y('Абонент 100003')));
      direct.rows.add(
        Message(
          2,
          100001,
          'Ответ',
          at.add(const Duration(seconds: 1)),
          recipient: 100002,
        ),
      );
      direct.changed();
      await tester.pumpAndSettle();
      expect(y('Миша'), lessThan(y('Кухня')));
      final scope = ProviderScope.containerOf(
        tester.element(find.text('Кухня')),
      );
      await scope.read(directChatProvider.notifier).deleteMessage('2');
      await tester.pumpAndSettle();
      expect(y('Кухня'), lessThan(y('Миша')));
      await direct.changePin(const PinChange('chat:100003', true));
      await tester.pumpAndSettle();
      expect(y('Абонент 100003'), lessThan(y('Кухня')));
      await direct.hideChat('chat:100003');
      await tester.pumpAndSettle();
      expect(find.text('Абонент 100003'), findsNothing);
      direct.rows.add(
        Message(
          3,
          100003,
          'Привет',
          DateTime.now().add(const Duration(minutes: 2)),
          recipient: 100001,
        ),
      );
      direct.changed();
      await tester.pumpAndSettle();
      expect(y('Абонент 100003'), lessThan(y('Кухня')));
      expect(find.byIcon(Icons.push_pin), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a group joins service events and messages under one day', (
    tester,
  ) async {
    final groups = MemoryGroups();
    addTearDown(groups.changed.close);
    await groups.create('g', 'Кухня', [100002], 'Я');
    final today = DateUtils.dateOnly(DateTime.now());
    final yesterday = DateTime(today.year, today.month, today.day - 1, 12);
    await groups.send(groups.session('g'), 'a', 'Новое');
    groups.posts.add((
      id: 'joined', sender: 100002, author: 'Миша', body: 'Вступил',
      reactions: const <int, int>{},
      revision: 0, encrypted: false, bodyEn: null, release: false, joined: true, sentAt: Timestamp.fromDate(yesterday), replyTo: null,
      photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
    ));
    await open(tester, groups);
    await tester.tap(find.text('Кухня'));
    await tester.pumpAndSettle();
    expect(find.text('Сегодня'), findsOneWidget);
    expect(find.text('Вчера'), findsOneWidget);
    double y(String text) => tester.getCenter(find.text(text)).dy;
    expect(y('Вчера'), lessThan(y('Вступил · Миша')));
    expect(y('Вступил · Миша'), lessThan(y('Сегодня')));
    expect(y('Сегодня'), lessThan(y('Новое')));
    await groups.send(groups.session('g'), 'b', 'Ещё');
    await tester.pumpAndSettle();
    expect(find.text('Сегодня'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('group and direct headers align at the left edge', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final width in [360.0, 1100.0]) {
      await tester.binding.setSurfaceSize(Size(width, 740));
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      await groups.create('g', 'Кухня', [100002], 'Я');
      await open(tester, groups);
      await tester.tap(find.text('Миша'));
      await tester.pumpAndSettle();
      final back = tester.getCenter(find.byType(BackButton));
      final icon = tester.getCenter(find.byIcon(Icons.forum_outlined));
      expect(back.dx, kMinInteractiveDimension / 2);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.byType(BackButton)), back);
      expect(tester.getCenter(find.byIcon(Icons.groups_outlined)), icon);
      expect(find.byTooltip('Участники'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets(
    'only pinned chats and groups can be dragged and keep their order',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final prefs = DevicePreferences();
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      final direct = DirectFake()..peers.addAll([100002, 100003]);
      await groups.create('100002', 'Кухня', [100002], 'Я');
      await groups.create('friends', 'Друзья', [100002], 'Я');
      await open(tester, groups, prefs: prefs, direct: direct);

      void expectOrder(List<String> labels) {
        final positions = labels
            .map((label) => tester.getCenter(find.text(label)).dy)
            .toList();
        expect(positions, orderedEquals([...positions]..sort()));
      }

      Future<void> move(String from, String to) async {
        Rect tile(String label) => tester.getRect(
          find.ancestor(of: find.text(label), matching: find.byType(ListTile)),
        );
        final start = tile(from);
        final end = tile(to);
        final delta = start.top < end.top
            ? end.bottom - start.bottom
            : end.top - start.top;
        final mouse = defaultTargetPlatform == TargetPlatform.windows;
        final gesture = await tester.startGesture(
          start.center,
          kind: mouse ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
        );
        if (!mouse) await tester.pump(const Duration(milliseconds: 650));
        for (var step = 0; step < 12; step++) {
          await gesture.moveBy(Offset(0, delta / 12));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        await gesture.up();
        await tester.pumpAndSettle();
      }

      expectOrder(['Кухня', 'Друзья', 'Миша', 'Абонент 100003']);
      await move('Миша', 'Кухня');
      expectOrder(['Кухня', 'Друзья', 'Миша', 'Абонент 100003']);
      Future<void> pin(String tooltip, {bool remove = false}) async {
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
        await tester.tap(find.text(remove ? 'Открепить' : 'Закрепить'));
        await tester.pumpAndSettle();
      }

      await pin('Участники группы Кухня');
      await pin('Участники группы Друзья');
      await pin('Редактировать имя абонента Миша');
      expect(find.byIcon(Icons.push_pin), findsNWidgets(3));
      await move('Миша', 'Кухня');
      expectOrder(['Миша', 'Кухня', 'Друзья', 'Абонент 100003']);
      await move('Кухня', 'Абонент 100003');
      expectOrder(['Миша', 'Друзья', 'Кухня', 'Абонент 100003']);
      await groups.rename('friends', 'Семья');
      await tester.pumpAndSettle();
      expectOrder(['Миша', 'Семья', 'Кухня', 'Абонент 100003']);
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, groups, prefs: prefs, direct: direct);
      expectOrder(['Миша', 'Семья', 'Кухня', 'Абонент 100003']);
      await pin('Участники группы Семья', remove: true);
      expectOrder(['Миша', 'Кухня', 'Семья', 'Абонент 100003']);
      await direct.hideChat('chat:100003');
      direct.peers.add(100004);
      direct.changed();
      await tester.pumpAndSettle();
      expect(find.text('Абонент 100003'), findsNothing);
      expectOrder(['Миша', 'Кухня', 'Семья', 'Абонент 100004']);
      await tester.tap(find.text('Миша'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Видеозвонок'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('only my own profile offers the avatar editor', (tester) async {
    final groups = MemoryGroups();
    addTearDown(groups.changed.close);
    await open(tester, groups);
    await tester.tap(find.byTooltip('Редактировать имя абонента Миша'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Профиль абонента'));
    await tester.pumpAndSettle();
    expect(find.text('Изменить фото'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Мой профиль'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить фото'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрать фото'), findsOneWidget);
    expect(find.text('Сделать снимок'), findsOneWidget);
    expect(find.text('Удалить фото'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final width in [280.0, 360.0, 1024.0]) {
    testWidgets('inbox avatars line up with the profile at width $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final groups = MemoryGroups();
      addTearDown(groups.changed.close);
      await groups.create('group', 'Кухня', [100002], 'Я');
      await groups.create('second', 'Друзья', [100003], 'Я');
      await open(tester, groups, photos: {
        AvatarId.user(100001),
        AvatarId.user(100002),
        const AvatarId.group('group'),
      });

      final photos = find.descendant(
        of: find.byType(Avatar),
        matching: find.byType(Image),
      );
      expect(photos, findsNWidgets(3));
      final profile = tester.getCenter(photos.first).dx;
      expect(
        tester.getTopLeft(photos.first).dx,
        tester.getTopLeft(find.text('Абоненты')).dx,
      );
      final nameStart = tester.getTopLeft(find.text('Я')).dx;
      expect(nameStart, tester.getTopRight(photos.first).dx + 8);
      for (final name in ['Кухня', 'Друзья', 'Миша', 'Абонент 100003']) {
        expect(tester.getTopLeft(find.text(name)).dx, nameStart, reason: name);
      }
      for (final icon in [
        photos.at(1),
        photos.at(2),
        find.byIcon(Icons.groups_outlined),
        find.byIcon(Icons.person_outline),
      ]) {
        expect(tester.getCenter(icon).dx, profile);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('inbox menus align with the profile on a phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final groups = MemoryGroups();
    await groups.create('group', 'Кухня', [100002], 'Я');
    await open(tester, groups);

    Finder dots(String tooltip) => find.descendant(
      of: find.byTooltip(tooltip),
      matching: find.byIcon(Icons.more_vert),
    );
    final profileX = tester.getCenter(dots('Мой профиль')).dx;
    expect(tester.getCenter(dots('Меню')).dx, profileX);
    expect(
      tester.getCenter(find.byIcon(Icons.settings_outlined)).dx,
      lessThan(profileX),
    );
    for (final peer in ['Миша', '100003']) {
      final menu = dots('Редактировать имя абонента $peer');
      expect(tester.getCenter(menu).dx, profileX);
    }
    final groupMenu = dots('Участники группы Кухня');
    expect(tester.getCenter(groupMenu).dx, profileX);
    await tester.tap(groupMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Участники группы'));
    await tester.pumpAndSettle();
    expect(find.text('Участники'), findsOneWidget);
    expect(find.byTooltip('Управление группой'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await groups.changed.close();
  });

  testWidgets(
    'reply to a member using the local name and hide a deleted quote',
    (tester) async {
      final groups = MemoryGroups();
      final session = groups.session('group');
      groups.records.add(GroupEntry(session.id, session: session));
      groups.titles[session.id] = 'Кухня';
      groups.posts.add((
        id: 'source',
        sender: 100002,
        author: 'Михаил',
        body: 'Во сколько?',
        photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
        replyTo: null,
        reactions: const <int, int>{100003: 1, 100004: 1},
        revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
        sentAt: Timestamp(2, 0),
      ));
      final direct = DirectFake()..peers.addAll([100002, 100003]);
      await open(tester, groups, direct: direct);
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
      await tester.longPress(find.text('2'));
      await tester.pumpAndSettle();
      expect(find.text('Лайки · 2'), findsOneWidget);
      expect(find.text('Абонент 100003'), findsOneWidget);
      expect(find.text('Абонент 100004'), findsOneWidget);
      expect(direct.votes, isEmpty);
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Не нравится'));
      await tester.pumpAndSettle();
      expect(direct.votes.single, ('source', session.id, -1));
      await tester.tap(find.byTooltip('Ответить'));
      await tester.pumpAndSettle();
      expect(find.text('Миша'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'В пять');
      await tester.pump();
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      expect(find.text('Во сколько?'), findsNWidgets(2));
      expect(groups.posts.first.replyTo, 'source');
      expect(find.text('В пять'), findsOneWidget);
      expect(find.byTooltip('Отменить ответ'), findsNothing);
      groups.posts.removeLast();
      groups.changed.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Во сколько?'), findsNothing);
      expect(find.text('Сообщение недоступно'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await groups.changed.close();
    },
  );

  testWidgets('a quote can refer to a photo outside the loaded group page', (
    tester,
  ) async {
    final groups = MemoryGroups();
    final session = groups.session('group');
    groups.records.add(GroupEntry(session.id, session: session));
    groups.titles[session.id] = 'Кухня';
    groups.posts.add((
      id: 'old',
      sender: 100002,
      author: 'Михаил',
      body: 'old image',
      reactions: const <int, int>{},
      revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
      photoId: 'photo', roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
      replyTo: null,
      sentAt: Timestamp(2, 0),
    ));
    for (var i = 1; i <= 39; i++) {
      await groups.send(session, 'post$i', 'Текст $i');
    }
    await groups.send(session, 'last', 'Ответ на фото', replyTo: 'old');
    await open(tester, groups);
    await tester.tap(find.text('Кухня'));
    await tester.pumpAndSettle();
    expect(find.text('Фото'), findsOneWidget);
    expect(find.text('Миша'), findsOneWidget);
    groups.posts.removeLast();
    groups.changed.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Сообщение недоступно'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await groups.changed.close();
  });

  testWidgets('group edits target the original group post without a new send', (tester) async {
    final groups = MemoryGroups();
    final session = groups.session('group');
    groups.records.add(GroupEntry(session.id, session:session));
    groups.titles[session.id]='Кухня';
    await groups.send(session,'post','Исходный текст');
    EditTarget? request;
    await open(tester,groups,saveEdit:(target,text,link) async {
      request=target;
      expect(text,'Правка');
    });
    await tester.tap(find.text('Кухня'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с сообщением'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Редактировать'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField),'Правка');
    expect(find.byTooltip('Отменить редактирование'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Отправить'));
    await tester.pumpAndSettle();
    expect(request?.group,'group');
    expect(request?.id,'post');
    expect(groups.posts, hasLength(1));
    expect(find.text('Редактирование сообщения'),findsNothing);
    await tester.pumpWidget(const SizedBox());
    await groups.changed.close();
  });

  test('removing the newest post does not roll the read cursor back', () {
    final entry = GroupEntry('group', readAt: Timestamp(3, 0), readId: 'b');
    GroupPost post(int second, String id) => (
      id: id,
      sender: 100002,
      author: 'Иван',
      body: 'Текст',
      reactions: const <int, int>{},
      revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
      photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
      replyTo: null,
      sentAt: Timestamp(second, 0),
    );
    expect(entry.hasRead(post(2, 'z')), isTrue);
    expect(entry.hasRead(post(3, 'a')), isTrue);
    expect(entry.hasRead(post(3, 'c')), isFalse);
    expect(entry.hasRead(post(4, 'a')), isFalse);
  });
  testWidgets(
    'only own group messages can be removed, using the current group id',
    (tester) async {
      final groups = MemoryGroups();
      final session = groups.session('group');
      groups.records.add(GroupEntry(session.id, session: session));
      groups.titles[session.id] = 'Кухня';
      await groups.send(session, 'post', 'Моё сообщение');
      await open(tester, groups);
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      final api = ProviderScope.containerOf(
        tester.element(find.text('Моё сообщение')),
        listen: false,
      ).read(directTransportProvider) as DirectFake;
      await tester.tap(find.byTooltip('Действия с сообщением'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Редактировать'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Моё сообщение');
      await tester.tap(find.byTooltip('Отменить редактирование'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Действия с сообщением'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить у всех'));
      await tester.pumpAndSettle();
      expect(api.deleted, [('post', 'group')]);
      groups.posts.clear();
      groups.changed.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Моё сообщение'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await groups.changed.close();
    },
  );
  testWidgets(
    'reading a group clears its badge after a temporary write failure',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final groups = RetryingReadGroups();
      final session = groups.session('group');
      groups.records.add(GroupEntry(session.id, session: session));
      groups.titles[session.id] = 'За столом';
      groups.posts.add((
        id: 'message1',
        sender: 100002,
        author: 'Миша',
        body: 'Привет',
        photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
        replyTo: null,
        reactions: const <int, int>{},
        revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
        sentAt: Timestamp(2, 0),
      ));
      await open(tester, groups);
      expect(find.byType(Badge), findsOneWidget);
      await tester.tap(find.text('За столом'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(groups.records.single.readId, 'message1');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(Badge), findsNothing);
      groups.posts.insert(0, (
        id: 'message2',
        sender: 100002,
        author: 'Миша',
        body: 'Ещё одно',
        photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
        replyTo: null,
        reactions: const <int, int>{},
        revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
        sentAt: Timestamp(3, 0),
      ));
      groups.changed.add(null);
      await tester.pumpAndSettle();
      expect(find.byType(Badge), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await groups.changed.close();
    },
  );
  testWidgets(
    'create from selected contacts and restore the group on reopening',
    (tester) async {
      final groups = MemoryGroups();
      await open(tester, groups);
      await tester.tap(find.byTooltip('Меню'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
      expect(find.byIcon(Icons.group_add_outlined), findsOneWidget);
      await tester.tap(find.text('Создать группу'));
      await tester.pumpAndSettle();
      final create = find.widgetWithText(FilledButton, 'Создать');
      expect(tester.widget<FilledButton>(create).onPressed, isNull);
      await tester.enterText(find.byType(TextField), '  За столом  ');
      await tester.tap(find.text('Миша'));
      await tester.pump();
      await tester.tap(find.text('Абонент 100003'));
      await tester.pump();
      await tester.tap(create);
      await tester.pumpAndSettle();
      final groupIcon = find.byIcon(Icons.groups_outlined);
      expect(groupIcon, findsOneWidget);
      for (final label in ['Миша', 'Абонент 100003']) {
        final contactIcon = find.descendant(
          of: find.widgetWithText(ListTile, label),
          matching: find.byIcon(Icons.person_outline),
        );
        expect(contactIcon, findsOneWidget);
        expect(
          tester.getCenter(contactIcon).dx,
          tester.getCenter(groupIcon).dx,
        );
      }
      expect(groups.guests, [100002, 100003]);
      expect(groups.author, 'Я');
      expect(find.text('За столом'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, groups);
      await tester.tap(find.text('Миша'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final send = find.widgetWithText(FilledButton, 'Отправить');
      Rect outline() {
        final box = InputDecorator.containerOf(
          tester.element(find.byType(EditableText)),
        )!;
        return box.localToGlobal(Offset.zero) & box.size;
      }

      final directOutline = outline();
      final directButton = tester.getRect(send);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('За столом'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Участники'), findsOneWidget);
      expect(outline(), directOutline);
      expect(tester.getRect(send), directButton);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      await tester.enterText(field, 'Групповое сообщение');
      await tester.pump();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Групповое сообщение'), findsOneWidget);
      await tester.tap(find.byTooltip('Участники'));
      await tester.pumpAndSettle();
      expect(find.text('Участники'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await groups.changed.close();
    },
  );
  testWidgets('owner edits the group, invites a contact and confirms removal', (
    tester,
  ) async {
    final groups = MemoryGroups();
    await groups.create('edit', 'Кухня', [], 'Я');
    await open(tester, groups);
    await tester.tap(find.text('Кухня'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Участники'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Управление группой'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.person_add_outlined), findsOneWidget);
    await tester.tap(find.text('Изменить фото'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрать фото'), findsOneWidget);
    expect(find.text('Сделать снимок'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Управление группой'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
    await tester.tap(find.text('Переименовать'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Семья');
    await tester.pump();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Семья'), findsOneWidget);
    await tester.tap(find.byTooltip('Управление группой'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить абонента'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.widgetWithText(SimpleDialogOption, 'Миша'),
        matching: find.byIcon(Icons.person_outline),
      ),
      findsOneWidget,
    );
    expect(find.widgetWithIcon(SimpleDialogOption, Icons.close), findsOneWidget);
    await tester.tap(find.text('Миша'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Отозвать приглашение'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(find.text('Миша'), findsOneWidget);
    await tester.tap(find.byTooltip('Отозвать приглашение'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отозвать'));
    await tester.pumpAndSettle();
    expect(find.text('Миша'), findsNothing);
    await tester.tap(find.byTooltip('Управление группой'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить группу'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    expect(groups.records, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await groups.changed.close();
  });
  testWidgets('only the owner can remove an active member with confirmation', (
    tester,
  ) async {
    final groups = MemoryGroups()..people[100002] = 'Миша';
    await groups.create('edit', 'Кухня', [], 'Я');
    for (final isOwner in [false, true]) {
      groups.ownerNumber = isOwner ? 100001 : 100002;
      await open(tester, groups);
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Участники'));
      await tester.pumpAndSettle();
      if (!isOwner) {
        expect(find.byTooltip('Управление группой'), findsNothing);
        expect(find.byTooltip('Удалить участника'), findsNothing);
      } else {
        await tester.tap(find.byTooltip('Удалить участника'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Удалить'));
        await tester.pumpAndSettle();
        expect(groups.people.containsKey(100002), isFalse);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
    await groups.changed.close();
  });
  for (final owner in [100001, 100002]) {
    testWidgets('hide group until a new message, owner $owner', (tester) async {
      final groups = MemoryGroups()..ownerNumber = owner;
      addTearDown(groups.changed.close);
      await groups.create('group', 'Кухня', [100002], 'Я');
      await groups.send(groups.session('group'), 'old', 'Старый текст');
      await open(tester, groups);
      await tester.tap(find.byTooltip('Участники группы Кухня'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Участники группы'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скрыть из списка'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скрыть из списка'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скрыть'));
      await tester.pumpAndSettle();
      expect(find.text('Кухня'), findsNothing);
      expect(groups.records.single.session, isNotNull);
      await groups.rename('group', 'Семья');
      await tester.pumpAndSettle();
      expect(find.text('Семья'), findsNothing);
      groups.posts.insert(0, (
        id: 'new',
        sender: 100002,
        author: 'Миша',
        body: 'Новое сообщение',
        photoId: null, roundSeconds: null, voiceSeconds: null, file: null,
        linkId: null, replyTo: null, reactions: const <int, int>{},
        revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
        sentAt: Timestamp.fromDate(DateTime.now().add(const Duration(seconds: 2))),
      ));
      groups.changed.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Семья'), findsOneWidget);
      expect(find.text('Миша: Новое сообщение'), findsOneWidget);
      groups.posts.removeAt(0);
      groups.changed.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Семья'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('group messages show photos only for other authors', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final groups = MemoryGroups();
    addTearDown(groups.changed.close);
    await groups.create('group', 'Кухня', [100002, 100003], 'Я');
    for (final sender in [100001, 100002, 100003]) {
      groups.posts.add((
        id: 'post-$sender',
        sender: sender,
        author: 'Абонент $sender',
        body: 'Текст $sender',
        photoId: null,
        roundSeconds: null,
        voiceSeconds: null,
        file: null,
        linkId: null,
        replyTo: null,
        reactions: const <int, int>{},
        revision: 0,
        encrypted: false,
        bodyEn: null, release: false, joined: false,
        sentAt: Timestamp.now(),
      ));
    }
    await open(tester, groups, photos: {
      AvatarId.user(100001),
      AvatarId.user(100002),
    });
    await tester.tap(find.text('Кухня'));
    await tester.pumpAndSettle();
    for (final sender in [100001, 100002, 100003]) {
      final body = find.text('Текст $sender');
      final bubble = find.ancestor(
        of: body,
        matching: find.byType(MessageBubble),
      );
      final photo = find.descendant(of: bubble, matching: find.byType(Image));
      final label = find.descendant(
        of: bubble,
        matching: find.textContaining(' · '),
      );
      if (sender == 100001 || sender == 100003) {
        expect(photo, findsNothing);
        if (sender == 100001) {
          expect(
            find.descendant(of: bubble, matching: find.byType(Avatar)),
            findsNothing,
          );
        }
        expect(find.byIcon(Icons.person_outline), findsNothing);
        expect(tester.getTopLeft(label).dx, tester.getTopLeft(body).dx);
      } else {
        expect(photo, findsOneWidget);
        expect(
          tester.getTopRight(photo).dx,
          lessThan(tester.getTopLeft(label).dx),
        );
        final avatar = find.ancestor(of: photo, matching: find.byType(Avatar));
        expect(tester.widget<Avatar>(avatar).id, AvatarId.user(sender));
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('queued group and direct messages hide my photo', (tester) async {
    final jpeg = img.encodeJpg(img.Image(width: 8, height: 8));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          avatarProvider(AvatarId.user(100002))
              .overrideWith((_) => Stream.value(jpeg)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                for (final group in [true, false])
                  QueuedBubble(
                    QueuedMessage('job-$group', {
                      'time': 0,
                      'body': 'Текст',
                      if (group) 'group': 'family' else 'peer': 100003,
                    }),
                    100002,
                    'Миша',
                    null,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final jobs = find.byType(QueuedBubble);
    expect(find.byIcon(Icons.schedule), findsNWidgets(2));
    expect(
      find.descendant(of: jobs, matching: find.byType(Avatar)),
      findsNothing,
    );
  });

  testWidgets('group message preview uses the same contact name as the chat', (
    tester,
  ) async {
    final groups = MemoryGroups();
    await groups.create('group', 'Кухня', [100002], 'Я');
    groups.posts.add((
      id: 'message',
      sender: 100002,
      author: 'Абонент 100002',
      body: 'Привет',
      photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
      replyTo: null,
      reactions: const <int, int>{},
      revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
      sentAt: Timestamp.now(),
    ));
    await open(tester, groups);
    expect(find.text('Миша: Привет'), findsOneWidget);
    await tester.tap(find.text('Кухня'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Миша · '), findsOneWidget);
    groups.posts.insert(0, (
      id: 'mine',
      sender: 100001,
      author: 'Я',
      body: 'Мой ответ',
      photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
      replyTo: null,
      reactions: const <int, int>{},
      revision: 0, encrypted: false, bodyEn: null, release: false, joined: false,
      sentAt: null,
    ));
    groups.changed.add(null);
    await tester.pumpAndSettle();

    Finder bubble(String body) => find
        .ancestor(
          of: find.text(body),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Container && widget.decoration is BoxDecoration,
          ),
        )
        .first;
    final outgoing = bubble('Мой ответ');
    final incoming = bubble('Привет');
    final colors = Theme.of(tester.element(find.text('Мой ответ'))).colorScheme;
    Color? fill(Finder bubble) =>
        (tester.widget<Container>(bubble).decoration as BoxDecoration).color;
    expect(fill(outgoing), colors.primaryContainer);
    expect(fill(incoming), colors.surfaceContainerHigh);
    expect(
      tester.getCenter(outgoing).dx,
      greaterThan(tester.getCenter(incoming).dx),
    );
    expect(
      find.descendant(of: outgoing, matching: find.byIcon(Icons.schedule)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await groups.changed.close();
  });

  testWidgets(
    'existing members see the join notice in the inbox and live conversation',
    (tester) async {
      final groups = MemoryGroups();
      await groups.create('group', 'Кухня', [100002], 'Я');
      await open(tester, groups);
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      groups.posts.add((
        id: 'joined',
        sender: 100002,
        author: 'Михаил',
        body: 'Приглашение принято',
        photoId: null, roundSeconds: null, voiceSeconds: null, file: null, linkId: null,
        replyTo: null,
        reactions: const <int, int>{},
        revision: 0, encrypted: false, bodyEn: null, release: false, joined: true,
        sentAt: Timestamp.now(),
      ));
      groups.changed.add(null);
      await tester.pumpAndSettle();
      const label = 'Приглашение принято · Миша';
      expect(tester.widget<Text>(find.text(label)).textAlign, TextAlign.center);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await groups.changed.close();
    },
  );
  testWidgets('accept and decline change only the selected invitation', (
    tester,
  ) async {
    final groups = MemoryGroups();
    for (final id in ['Кухня', 'Друзья']) {
      groups.titles[id] = id;
      groups.records.add(
        GroupEntry(id, inviter: 100002, invitedAt: DateTime(2026)),
      );
    }
    await open(tester, groups);
    groups.failNextResponse = true;
    await tester.tap(find.text('Принять').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Не удалось ответить'), findsOneWidget);
    expect(find.text('Принять'), findsNWidgets(2));
    await tester.tap(find.text('Принять').first);
    await tester.pumpAndSettle();
    expect(find.text('Принять'), findsOneWidget);
    await tester.tap(find.text('Отклонить'));
    await tester.pumpAndSettle();
    expect(groups.records.single.inviter, isNull);
    expect(find.text(groups.records.single.id), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await groups.changed.close();
  });
}
