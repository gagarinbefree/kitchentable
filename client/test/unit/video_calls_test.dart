import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/video_calls.dart';
import 'package:kitchentable/room_transport.dart';

class Wire implements VideoWire {
  @override
  void Function(Map<String, dynamic>)? onVideo;
  final sent = <String>[];
  bool rejectAccept = false;
  @override
  Future<Object?> video(String method, List<Object> args) async {
    sent.add(method);
    if (rejectAccept && method == 'VideoAccept') {
      throw StateError('Already answered');
    }
    return null;
  }
}

void main() {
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
