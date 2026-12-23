import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/video_calls.dart';
import 'package:kitchentable/room_transport.dart';

class Wire implements VideoWire {
  @override
  void Function(Map<String, dynamic>)? onVideo;
  final sent = <String>[];
  List<Object> arguments = [];
  bool rejectAccept = false;
  @override
  Future<Object?> video(String method, List<Object> args) async {
    sent.add(method);
    arguments = args;
    if (rejectAccept && method == 'VideoAccept') {
      throw StateError('Already answered');
    }
    return null;
  }
}

void main() {
  test(
    'another device answering silently clears active and suspended rings',
    () async {
      final wire = Wire();
      final calls = VideoController(wire);
      addTearDown(calls.dispose);
      for (final visible in [true, false]) {
        calls.foreground = visible;
        wire.onVideo!({'id': 'ring', 'kind': 'ring', 'peer': 2});
        wire.onVideo!({'id': 'ring', 'kind': 'answeredElsewhere'});
        calls.foreground = true;
        expect(calls.current, isNull);
        expect(calls.notice, isNull);
        expect(wire.sent, isEmpty);
      }
    },
  );
  test(
    'voice calls request audio only and signal the same mode on answer',
    () async {
      final wire = Wire();
      final controller = VideoController(wire);
      addTearDown(controller.dispose);
      await controller.dial(2, voice: true);
      expect(wire.arguments, [controller.current!.id, 2, true]);
      expect(controller.current!.mediaConstraints, {
        'audio': true,
        'video': false,
      });
      expect(controller.current!.speaker, isFalse);
      expect(controller.current!.canContinueInBackground, isFalse);
      controller.current!.backgroundAudio = true;
      controller.current!.phase = VideoPhase.connected;
      expect(controller.current!.canContinueInBackground, isTrue);
      await controller.hangUp();
      controller.foreground = false;
      wire.onVideo!({'id': 'voice', 'kind': 'ring', 'peer': 2, 'voice': true});
      controller.openIncoming('voice', true);
      controller.foreground = true;
      await controller.current!.work;
      expect(wire.sent.last, 'VideoAccept');
      expect(wire.arguments, ['voice', true]);
      expect(controller.current!.mediaConstraints['video'], isFalse);
      expect(controller.current!.local, isNull);
      await controller.hangUp();
      wire.onVideo!({'id': 'old', 'kind': 'ring', 'peer': 2});
      expect(controller.current!.mediaConstraints['video'], isA<Map>());
      expect(controller.current!.speaker, isTrue);
      expect(controller.current!.canContinueInBackground, isFalse);
    },
  );

  test('losing a race to answer dismisses only this invitation', () async {
    final wire = Wire()..rejectAccept = true;
    final calls = VideoController(wire);
    wire.onVideo!({'id': 'ring', 'kind': 'ring', 'peer': 2});
    await calls.accept();
    expect(calls.current, isNull);
    expect(wire.sent, ['VideoAccept']);
    calls.dispose();
  });

  test('receiving a call waits for consent and ignores stale events', () async {
    final wire = Wire();
    final calls = VideoController(wire);
    wire.onVideo!({'id': 'first', 'kind': 'ring', 'peer': 2});
    expect(calls.current!.phase, VideoPhase.incoming);
    wire.onVideo!({'id': 'other', 'kind': 'ended'});
    expect(calls.current!.peer, 2);
    await calls.hangUp();
    expect(wire.sent, ['VideoDecline']);
    expect(calls.current, isNull);
    calls.dispose();
  });

  test(
    'disconnect clears an outgoing call without waiting for a timeout',
    () async {
      final wire = Wire();
      final calls = VideoController(wire);
      await calls.dial(2);
      expect(wire.sent, ['VideoStart']);
      wire.onVideo!({'kind': 'offline'});
      expect(calls.current, isNull);
      calls.dispose();
    },
  );
}
