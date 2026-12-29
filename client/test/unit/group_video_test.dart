import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/video_calls.dart';
import 'package:kitchentable/video_page.dart';
import 'package:material_ui/material_ui.dart';

import '../groups_test.dart' show MemoryGroups;
import '../video_page_test.dart' show VideoPeer;

class _DelayedStart extends VideoPeer {
  final ready = Completer<void>();

  @override
  Future<Object?> video(String method, List<Object> args) async {
    requests.add(method);
    if (method == 'GroupVideoStart') await ready.future;
    return null;
  }
}

void main() {
  test(
    'cancel before the invitations are created still stops ringing',
    () async {
      final api = _DelayedStart();
      final video = VideoController(api);
      addTearDown(video.dispose);
      final starting = video.dialGroup('room', 'Семья', 100001);
      final ending = video.hangUp();
      expect(video.current, isNull);
      expect(api.requests, ['GroupVideoStart']);
      api.ready.complete();
      await Future.wait([starting, ending]);
      expect(api.requests, ['GroupVideoStart', 'VideoEnd']);
    },
  );

  test('decline a group invitation without requesting any media', () async {
    final api = VideoPeer();
    final video = VideoController(api);
    addTearDown(video.dispose);
    api.onVideo!({
      'id': 'invite',
      'kind': 'ring',
      'peer': 100002,
      'groupTitle': 'Семья',
    });
    await video.hangUp();
    expect(video.current, isNull);
    expect(api.requests, ['VideoDecline']);
  });

  testWidgets('a group offers only video and cancelling stops invitations', (
    tester,
  ) async {
    final api = VideoPeer();
    final groups = MemoryGroups();
    addTearDown(groups.changed.close);
    await groups.create('g', 'Друзья', [100002, 100003], 'Я');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          directTransportProvider.overrideWithValue(api),
          groupStoreProvider.overrideWithValue(groups),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Друзья'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Голосовой звонок'), findsNothing);
    await tester.tap(find.byTooltip('Групповой видеозвонок'));
    await tester.pumpAndSettle();
    expect(api.requests, contains('GroupVideoStart'));
    expect(find.text('Друзья'), findsOneWidget);
    expect(find.text('Вызываем участников…'), findsOneWidget);
    await tester.tap(find.text('Завершить'));
    await tester.pumpAndSettle();
    expect(api.requests.last, 'VideoEnd');
    expect(find.byType(VideoPage), findsNothing);
  });
  test('ring on several devices, silence after another answers without opening camera', () async {
    final api = VideoPeer();
    final video = VideoController(api);
    addTearDown(video.dispose);
    api.onVideo!({
      'id': 'invite',
      'kind': 'ring',
      'peer': 100002,
      'groupTitle': 'Семья',
      'voice': false,
    });
    expect(video.current!.groupTitle, 'Семья');
    expect(video.current!.voice, isFalse);
    expect(video.current!.capture, isNull);
    api.onVideo!({'id': 'invite', 'kind': 'answeredElsewhere'});
    expect(video.current, isNull);
    expect(api.requests, isEmpty);
  });
  testWidgets(
    'narrow screen shows a tile per participant and keeps controls visible',
    (tester) async {
      tester.view.physicalSize = const Size(320, 520);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final video = VideoController(VideoPeer());
      addTearDown(video.dispose);
      final call = VideoSession('room', 100001, true, groupTitle: 'Семья')
        ..phase = VideoPhase.connected;
      call.participants.addAll([100002, 100003, 100004]);
      await tester.pumpWidget(
        MaterialApp(
          home: VideoPage(
            controller: video,
            call: call,
            name: 'Семья',
            names: const {100002: 'Лена', 100003: 'Дима', 100004: 'Ира'},
          ),
        ),
      );
      expect(find.text('Лена'), findsOneWidget);
      expect(find.text('Ира'), findsOneWidget);
      expect(find.text('Дима'), findsOneWidget);
      expect(find.text('Вы'), findsOneWidget);
      expect(find.text('Завершить'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
