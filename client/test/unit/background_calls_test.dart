import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/video_calls.dart';

class BackgroundWire implements VideoWire {
  @override
  void Function(Map<String, dynamic>)? onVideo;
  final sent = <String>[];
  @override
  Future<Object?> video(String method, List<Object> args) async {
    sent.add(method);
    return null;
  }
}

void main() {
  test(
    'a background invitation waits for resume without declining the caller',
    () {
      final wire = BackgroundWire();
      final controller = VideoController(wire)..foreground = false;
      wire.onVideo!({'id': 'ring', 'kind': 'ring', 'peer': 2});
      expect(controller.current, isNull);
      expect(wire.sent, isEmpty);
      controller.foreground = true;
      expect(controller.current?.id, 'ring');
      controller.dispose();
    },
  );
  test('a cancelled background invitation never opens on resume', () {
    final wire = BackgroundWire();
    final controller = VideoController(wire)..foreground = false;
    wire.onVideo!({'id': 'ring', 'kind': 'ring', 'peer': 2});
    wire.onVideo!({'id': 'ring', 'kind': 'ended'});
    controller.foreground = true;
    expect(controller.current, isNull);
    controller.dispose();
  });
  test('expired invitations do not open the camera or an incoming screen', () {
    final wire = BackgroundWire();
    final controller = VideoController(wire);
    wire.onVideo!({
      'id': 'old',
      'kind': 'ring',
      'peer': 2,
      'expiresAt': DateTime.now()
          .subtract(const Duration(seconds: 1))
          .millisecondsSinceEpoch,
    });
    expect(controller.current, isNull);
    controller.dispose();
  });
  test(
    'notification consent accepts only the matching incoming call',
    () async {
      final wire = BackgroundWire();
      final controller = VideoController(wire);
      controller.openIncoming('ring', true);
      wire.onVideo!({'id': 'ring', 'kind': 'ring', 'peer': 2});
      await Future<void>.delayed(Duration.zero);
      expect(wire.sent, ['VideoAccept']);
      expect(controller.current?.phase, VideoPhase.connecting);
      controller.dispose();
    },
  );
}
