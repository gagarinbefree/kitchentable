import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/profiles.dart';
import 'package:material_ui/material_ui.dart';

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
  Future<void> send(GroupSession s, String id, String body) async {
    posts.insert(0, (
      id: id,
      sender: 100001,
      author: s.name,
      body: body,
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
  Stream<String> title(String id) => Stream.value(titles[id]!);
  @override
  Stream<Map<int, String>> members(String id) => Stream.value({100001: 'Я'});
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

Future<void> open(WidgetTester tester, MemoryGroups groups) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        directTransportProvider.overrideWithValue(
          DirectFake()..peers.addAll([100002, 100003]),
        ),
        groupStoreProvider.overrideWithValue(groups),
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
    'create from selected contacts and restore the group on reopening',
    (tester) async {
      final groups = MemoryGroups();
      await open(tester, groups);
      await tester.tap(find.byTooltip('Меню'));
      await tester.pumpAndSettle();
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
      await tester.pageBack();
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
