import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:kitchentable/message_composer.dart';
import 'package:kitchentable/round_video.dart';
import 'package:kitchentable/voice_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../photo_transfer_test.dart' show MemoryPhotos;
import 'round_video_test.dart' show BufferingPlayback;

class TestMic implements RoundRecorder {
  bool closed = false;
  int starts = 0;
  @override
  Future<void> prepare() async {}
  @override
  Future<void> start() async {
    starts++;
  }

  @override
  Widget preview() => const Icon(Icons.mic);
  @override
  Future<Uint8List> stop() async => voiceWav(Uint8List(32000 * 60));
  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  testWidgets('a small phone has room for a mic and a send action', (
    tester,
  ) async {
    final controller = TextEditingController(text: 'текст');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [photoSyncProvider.overrideWithValue(null)],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: MessageComposer(
                attachment: const AttachPhoto(peer: 14),
                controller: controller,
                sending: false,
                onSend: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byTooltip('Записать голосовое сообщение'), findsOneWidget);
    expect(find.byTooltip('Отправить'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('starting another clip pauses the current voice message', (
    tester,
  ) async {
    final first = BufferingPlayback();
    final second = BufferingPlayback();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final player in [first, second])
                RoundPlayer(
                  voice: true,
                  clip: (bytes: voiceWav(Uint8List(32000)), seconds: 1),
                  createPlayback: (_) => player,
                ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Прослушать').first);
    await tester.pump(const Duration(milliseconds: 300));
    final sweep = find.byKey(const ValueKey('progress-sweep'));
    expect(sweep, findsOneWidget);
    expect(first.playing, isTrue);
    await tester.tap(find.byTooltip('Прослушать'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(sweep, findsOneWidget);
    expect(first.playing, isFalse);
    expect(second.playing, isTrue);
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    expect(second.playing, isFalse);
    expect(sweep, findsNothing);
  });

  test(
    'WAV has a hard one minute limit and rejects an empty or corrupt take',
    () {
      expect(() => voiceWav(Uint8List(4)), throwsFormatException);
      final wav = voiceWav(Uint8List(32000 * 61));
      expect(wav.length, 44 + 32000 * 60);
      expect(voiceDuration(wav), 60);
      expect(voiceDuration(voiceWav(Uint8List(32002))), 2);
      wav[22] = 2;
      expect(() => voiceDuration(wav), throwsFormatException);
    },
  );

  testWidgets(
    'voice stops at 60 seconds and waits for review or cancellation',
    (tester) async {
      RoundClip? sent;
      late TestMic mic;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  mic = TestMic();
                  sent = await Navigator.push<RoundClip>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          RoundRecording(recorder: mic, voice: true),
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
        await tester.pump(const Duration(seconds: 65));
        expect(mic.starts, 0);
        expect(find.text('0:00 / 1:00'), findsOneWidget);
        expect(find.byTooltip('Остановить запись'), findsNothing);
        await tester.tap(find.text('Начать запись'));
        await tester.pump();
        expect(mic.starts, 1);
        expect(find.textContaining('/ 1:00'), findsOneWidget);
        await tester.pump(const Duration(seconds: 59));
        expect(mic.closed, isFalse);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(mic.closed, isTrue);
        expect(find.byTooltip('Прослушать'), findsOneWidget);
        expect(find.text('1:00'), findsOneWidget);
        expect(sent, isNull);
        await tester.tap(find.text(cancel ? 'Отмена' : 'Отправить'));
        await tester.pumpAndSettle();
        if (cancel) expect(sent, isNull);
      }
      expect(sent!.seconds, 60);
    },
  );

  test(
    'voice outbox uses separate files for direct and group messages',
    () async {
      for (final group in [true, false]) {
        final disk = MemoryPhotos(), published = Completer<Uri>();
        final sync = PhotoSync(
          () async => {},
          () => const Stream.empty(),
          17,
          disk,
          (_) {},
          client: MockClient((req) async {
            if (req.method == 'PUT') {
              return http.Response(
                jsonEncode({
                  'offset':
                      int.parse(req.url.queryParameters['offset']!) +
                      req.bodyBytes.length,
                }),
                200,
              );
            }
            published.complete(req.url);
            return http.Response('', 204);
          }),
        );
        addTearDown(sync.dispose);
        final wav = voiceWav(Uint8List(60 * 32000));
        final id = await sync.enqueue(
          wav,
          voiceSeconds: 60,
          peer: group ? null : 12,
          group: group ? 'room' : null,
        );
        final query = (await published.future.timeout(
          const Duration(seconds: 4),
        )).queryParameters;
        expect(query['voiceSeconds'], '60');
        expect(query['roundSeconds'], isNull);
        expect(query[group ? 'group' : 'peer'], group ? 'room' : '12');
        expect(disk.files['voice-$id'], same(wav));
        expect(disk.files['image-$id'], isNull);
        await expectLater(
          sync.enqueue(wav, peer: 12, voiceSeconds: 61),
          throwsFormatException,
        );
        await expectLater(
          sync.enqueue(wav, peer: 12, voiceSeconds: 60, roundSeconds: 1),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'recipient confirms only after local storage and recall removes audio',
    () async {
      final disk = MemoryPhotos();
      final bytes = voiceWav(Uint8List(32000));
      final queue = StreamController<Map<String, Map<String, dynamic>>>();
      final saved = Completer<void>(), removed = Completer<void>();
      final sync = PhotoSync(
        () async => {},
        () => queue.stream,
        17,
        disk,
        (id) {
          if (!disk.files.containsKey('voice-$id')) removed.complete();
        },
        client: MockClient((req) async {
          if (req.method == 'GET') {
            expect(req.url.queryParameters['voice'], 'true');
            return http.Response.bytes(bytes, 200);
          }
          expect(req.url.path, endsWith('/saved'));
          expect(disk.files['voice-test'], orderedEquals(bytes));
          if (!saved.isCompleted) saved.complete();
          return http.Response('', 204);
        }),
      );
      addTearDown(sync.dispose);
      addTearDown(queue.close);
      sync.start();
      queue.add({
        'test': {
          'voiceSeconds': 1,
          'size': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
        },
      });
      await saved.future.timeout(const Duration(seconds: 3));
      sync.revoke({'test'});
      await removed.future.timeout(const Duration(seconds: 3));
      expect(disk.files, isEmpty);
    },
  );
}
