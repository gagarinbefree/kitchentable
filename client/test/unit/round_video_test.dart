import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kitchentable/message_bubble.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/round_video.dart';
import 'package:kitchentable/round_playback_io.dart'
    if (dart.library.js_interop) 'package:kitchentable/round_playback_web.dart';
import 'package:material_ui/material_ui.dart';

import '../photo_transfer_test.dart' show MemoryPhotos;

class FakeRecorder implements RoundRecorder {
  bool closed = false;
  int starts = 0;
  Completer<void>? starting;
  @override
  Future<void> prepare() async {
    opens++;
    closed = false;
    if (denied) throw const FormatException('Нет доступа');
  }

  int opens = 0;
  bool denied = false;
  @override
  Future<void> start() async {
    starts++;
    await starting?.future;
  }

  @override
  Widget preview() => const Text('camera');
  @override
  Future<Uint8List> stop() async => Uint8List.fromList([1, 2, 3]);
  @override
  Future<void> close() async {
    closed = true;
  }
}

class BufferingPlayback extends RoundPlayback {
  BufferingPlayback() : super(9);

  @override
  Future<void> load(Uint8List bytes) async {}
  @override
  bool get ready => true;
  @override
  bool playing = false;
  @override
  bool completed = false;
  @override
  Widget frame() => const SizedBox.expand();
  @override
  Future<void> play() async {
    playing = true;
    completed = false;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    playing = false;
    notifyListeners();
  }

  void signal({bool ended = false}) {
    playing = false;
    completed = ended;
    notifyListeners();
  }
}

void main() {
  testWidgets('buffering never flashes play or shrinks the active clip', (
    tester,
  ) async {
    final playback = BufferingPlayback();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RoundPlayer(
            clip: (bytes: Uint8List(4), seconds: 9),
            createPlayback: (_) => playback,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final play = find.byIcon(Icons.play_arrow_rounded);
    await tester.tap(play);
    await tester.pumpAndSettle();
    expect(play, findsNothing);
    playback.signal();
    await tester.pump();
    expect(play, findsNothing);
    expect(tester.getSize(find.byTooltip('Пауза')), const Size.square(220));
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    expect(play, findsOneWidget);
    await tester.tap(play);
    await tester.pumpAndSettle();
    playback.signal(ended: true);
    await tester.pump();
    expect(play, findsOneWidget);
  });

  test('recordings containing only headers cannot be sent', () {
    expect(() => validateCapture(Uint8List(110)), throwsFormatException);
  });

  test(
    'video queue stores separate bytes, duration, recipient and group',
    () async {
      for (final direct in [true, false]) {
        final disk = MemoryPhotos();
        final sent = Completer<Uri>();
        final sync = PhotoSync(
          () async => {},
          () => const Stream.empty(),
          17,
          disk,
          (_) {},
          client: MockClient((req) async {
            if (req.method == 'PUT') return http.Response('{"offset":3}', 200);
            sent.complete(req.url);
            return http.Response('', 204);
          }),
        );
        addTearDown(sync.dispose);
        final bytes = Uint8List.fromList([1, 2, 3]);
        final id = await sync.enqueue(
          bytes,
          peer: direct ? 18 : null,
          group: direct ? null : 'room',
          roundSeconds: 9,
        );
        final url = await sent.future.timeout(const Duration(seconds: 3));
        expect(url.queryParameters['roundSeconds'], '9');
        expect(
          url.queryParameters[direct ? 'peer' : 'group'],
          direct ? '18' : 'room',
        );
        expect(url.queryParameters['sha256'], sha256.convert(bytes).toString());
        expect(await disk.read('video-$id'), bytes);
        expect(await disk.read('image-$id'), isNull);
        await expectLater(
          sync.enqueue(bytes, peer: 18, roundSeconds: 31),
          throwsFormatException,
        );
      }
    },
  );

  testWidgets('record, preview, discard or explicitly send at the time limit', (
    tester,
  ) async {
    RoundClip? result;
    late FakeRecorder recorder;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                recorder = FakeRecorder();
                result = await Navigator.push<RoundClip>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => RoundRecording(recorder: recorder),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    for (final cancel in [true, false]) {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('camera'), findsOneWidget);
      await tester.pump(const Duration(seconds: 35));
      expect(recorder.starts, 0);
      expect(find.byTooltip('Остановить запись'), findsNothing);
      expect(find.text('0:00 / 0:30'), findsOneWidget);
      await tester.tap(find.text('Начать запись'));
      await tester.pump();
      expect(recorder.starts, 1);
      expect(find.textContaining('/ 0:30'), findsOneWidget);
      await tester.pump(Duration(seconds: cancel ? 2 : 29));
      expect(recorder.closed, isFalse);
      if (!cancel) await tester.pump(const Duration(seconds: 1));
      if (cancel) await tester.tap(find.byTooltip('Остановить запись'));
      // Platform video decoding is asynchronous. The draft can be discarded
      // or sent as soon as its bytes are available.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(RoundPlayer), findsOneWidget);
      expect(
        tester.getSize(find.byTooltip('Воспроизвести кружочек')),
        const Size.square(190),
      );
      expect(recorder.closed, isTrue);
      expect(result, isNull);
      await tester.tap(find.text(cancel ? 'Отмена' : 'Отправить'));
      await tester.pumpAndSettle();
      if (cancel) expect(result, isNull);
    }
    expect(result!.seconds, 30);
    expect(result!.bytes, [1, 2, 3]);
  });

  test(
    'recipient saves video before confirming and removes it on recall',
    () async {
      final disk = MemoryPhotos();
      final bytes = Uint8List.fromList([3, 2, 1]);
      final ack = Completer<void>(), removed = Completer<void>();
      final queue = StreamController<Map<String, Map<String, dynamic>>>();
      final sync = PhotoSync(
        () async => {},
        () => queue.stream,
        18,
        disk,
        (id) {
          if (!disk.files.containsKey('video-$id')) removed.complete();
        },
        client: MockClient((req) async {
          if (req.method == 'GET') return http.Response.bytes(bytes, 200);
          expect(req.url.path, endsWith('/saved'));
          expect(disk.files['video-clip'], orderedEquals(bytes));
          expect(disk.files.containsKey('image-clip'), isFalse);
          if (!ack.isCompleted) ack.complete();
          return http.Response('', 204);
        }),
      );
      addTearDown(queue.close);
      addTearDown(sync.dispose);
      sync.start();
      queue.add({
        'clip': {
          'size': 3,
          'sha256': sha256.convert(bytes).toString(),
          'roundSeconds': 5,
        },
      });
      await ack.future.timeout(const Duration(seconds: 3));
      sync.revoke({'clip'});
      await removed.future.timeout(const Duration(seconds: 3));
      expect(disk.files, isEmpty);
    },
  );

  testWidgets('camera can retry after access fails without starting a clip', (
    tester,
  ) async {
    final recorder = FakeRecorder()..denied = true;
    await tester.pumpWidget(
      MaterialApp(home: RoundRecording(recorder: recorder)),
    );
    await tester.pumpAndSettle();
    expect(recorder.closed, isTrue);
    recorder.denied = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('camera'), findsOneWidget);
    expect(recorder.starts, 0);
    expect(recorder.opens, 2);
  });

  testWidgets('idle camera reopens on resume and waits for manual start', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final recorder = FakeRecorder();
    await tester.pumpWidget(
      MaterialApp(home: RoundRecording(recorder: recorder)),
    );
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    expect(recorder.closed, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(recorder.opens, 2);
    expect(find.text('Начать запись'), findsOneWidget);
    expect(recorder.starts, 0);
  });

  testWidgets('cancelling the camera preview never starts recording', (
    tester,
  ) async {
    final recorder = FakeRecorder();
    await tester.pumpWidget(
      MaterialApp(home: RoundRecording(recorder: recorder)),
    );
    await tester.pump();
    expect(find.text('camera'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(recorder.starts, 0);
    expect(recorder.closed, isTrue);
  });

  testWidgets('rapid presses start once and the timer waits for the device', (
    tester,
  ) async {
    final recorder = FakeRecorder()..starting = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(home: RoundRecording(recorder: recorder)),
    );
    await tester.pump();
    await tester.tap(find.text('Начать запись'));
    await tester.tap(find.text('Начать запись'));
    await tester.pump(const Duration(seconds: 5));
    expect(recorder.starts, 1);
    expect(find.byTooltip('Остановить запись'), findsNothing);
    recorder.starting!.complete();
    await tester.pump();
    expect(find.textContaining('0:00 / 0:30'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('0:01 / 0:30'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'going to background releases camera and discards the recording',
    (tester) async {
      final recorder = FakeRecorder();
      await tester.pumpWidget(
        MaterialApp(home: RoundRecording(recorder: recorder)),
      );
      await tester.pump();
      expect(find.text('camera'), findsOneWidget);
      await tester.tap(find.text('Начать запись'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(recorder.closed, isTrue);
      expect(find.text('Запись прервана'), findsOneWidget);
      expect(find.text('Отправить'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    },
  );

  testWidgets('incoming round video has circular play control and duration', (
    tester,
  ) async {
    final disk = MemoryPhotos();
    await disk.write('video-clip', Uint8List.fromList([1, 2, 3]));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          photoStorageProvider.overrideWithValue(disk),
          photoSyncProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MessageBubble(
              text: 'Видеокружок',
              time: DateTime(2026),
              mine: false,
              author: 'Анна',
              status: null,
              photoId: 'clip',
              roundSeconds: 9,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ClipOval), findsWidgets);
    expect(find.text('0:09'), findsOneWidget);
    final preview = find.byTooltip('Воспроизвести кружочек');
    expect(tester.getSize(preview), const Size.square(110));
    final play = find.byIcon(Icons.play_arrow_rounded);
    expect(
      tester.getRect(play).bottom,
      lessThan(tester.getRect(find.text('0:09')).top),
    );
  });
}
