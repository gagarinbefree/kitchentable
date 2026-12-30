import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/windows_notifications.dart';
import 'package:material_ui/material_ui.dart';

import '../support/direct_fake.dart';

class _Peer extends DirectFake implements VideoWire {
  final edits = StreamController<MessageRemovals>.broadcast();
  @override
  Stream<MessageRemovals> watchRemovals(int owner) => edits.stream;
  @override
  void Function(Map<String, dynamic>)? onVideo;
  @override
  Future<Object?> video(String method, List<Object> args) async => null;
}

class _Toasts implements WindowsToasts {
  final shown = <(String, String, String)>[];
  final removed = <String>[];
  late void Function(String) open;
  @override
  void start(void Function(String) activate) => open = activate;
  @override
  void show(String target, String title, String body) =>
      shown.add((target, title, body));
  @override
  void cancel(String target) => removed.add(target);
}

void main() {
  testWidgets(
    'Windows tray alerts carry new message text and dismiss calls answered elsewhere',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final toasts = _Toasts();
      final peer = _Peer()
        ..peers.add(100002)
        ..groupNames[100002] = 'Анна';
      Message msg(int id, {bool mine = false}) => Message(
        id,
        mine ? 100001 : 100002,
        'Текст $id <&>',
        DateTime(2026),
        recipient: mine ? 100002 : 100001,
      );
      peer.rows.add(msg(1));
      final session = (id: 'test', name: 'Я', joinedAt: Timestamp(1, 0));
      final posts = StreamController<List<GroupPost>>.broadcast();
      GroupPost post(int id, {bool mine = false}) => (
        id: '$id',
        sender: mine ? 100001 : 100002,
        author: 'Автор',
        body: 'Группа $id',
        revision: 0,
        encrypted: false,
        bodyEn: null, joined: false,
        reactions: const <int, int>{},
        photoId: null,
        file: null,
        linkId: null,
        roundSeconds: null,
        voiceSeconds: null,
        replyTo: null,
        sentAt: Timestamp(id, 0),
      );
      void state(AppLifecycleState value) =>
          tester.binding.handleAppLifecycleStateChanged(value);
      try {
        state(AppLifecycleState.resumed);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              directTransportProvider.overrideWithValue(peer),
              windowsToastsProvider.overrideWithValue(toasts),
              groupEntriesProvider.overrideWith(
                (ref) => Stream.value([GroupEntry('test', session: session)]),
              ),
              groupDetailsProvider('test').overrideWith(
                (ref) => Stream.value((title: 'Друзья', owner: 100001)),
              ),
              groupHistoryProvider((session: session, limit: 1))
                  .overrideWith((ref) => posts.stream),
              groupHistoryProvider((session: session, limit: 40))
                  .overrideWith((ref) => Stream.value([post(3)])),
            ],
            child: const MyApp(),
          ),
        );
        await tester.pumpAndSettle();
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.hidden);
        posts.add([post(2)]);
        peer.changed();
        await tester.pump();
        expect(toasts.shown, isEmpty);
        peer.rows.add(msg(2));
        peer.changed();
        await tester.pump();
        expect(toasts.shown, [('chat:100002', 'Анна', 'Текст 2 <&>')]);
        peer.rows.last = Message(
          2,
          100002,
          'Исправлено',
          DateTime(2026),
          recipient: 100001,
          revision: 1,
        );
        peer.edits.add(const MessageRemovals(edits: {2: 1}));
        await tester.pump();
        await tester.pump();
        expect(toasts.shown, hasLength(1));
        posts.add([post(3)]);
        await tester.pump();
        expect(toasts.shown.last, ('group:test', 'Друзья · Анна', 'Группа 3'));
        posts.add([post(3)]);
        posts.add([post(2)]);
        posts.add([post(4, mine: true)]);
        peer.rows.add(msg(3, mine: true));
        peer.changed();
        await tester.pump();
        expect(toasts.shown, hasLength(2));
        peer.onVideo!({
          'kind': 'ring',
          'id': 'ring1',
          'peer': 100002,
          'voice': true,
        });
        await tester.pump();
        expect(toasts.shown.last, (
          'call',
          'Анна',
          'Входящий голосовой звонок',
        ));
        peer.onVideo!({'kind': 'answeredElsewhere', 'id': 'ring1'});
        await tester.pump();
        expect(toasts.removed, contains('call'));
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        peer.rows.add(msg(4));
        peer.changed();
        await tester.pumpAndSettle();
        expect(toasts.shown, hasLength(3));
        toasts.open('chat:100002');
        await tester.pumpAndSettle();
        expect(find.byTooltip('Голосовой звонок'), findsOneWidget);
        expect(toasts.removed, contains('chat:100002'));
        toasts.open('group:test');
        await tester.pumpAndSettle();
        expect(find.byTooltip('Участники'), findsOneWidget);
        expect(find.text('Друзья'), findsOneWidget);
        toasts.open('group:test');
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byTooltip('Голосовой звонок'), findsOneWidget);
      } finally {
        state(AppLifecycleState.resumed);
        await tester.pumpWidget(const SizedBox.shrink());
        await posts.close();
        await peer.edits.close();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
