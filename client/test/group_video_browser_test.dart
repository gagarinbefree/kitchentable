@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/video_calls.dart';

// Run with ci/test-web.ps1 -SyntheticMedia to use virtual devices only.
class _Endpoint implements VideoWire {
  _Endpoint(this.number, this.room);
  final int number;
  final Map<int, _Endpoint> room;
  late final controller = VideoController(this);
  @override
  void Function(Map<String, dynamic>)? onVideo;
  void emit(String kind, [Map<String, dynamic> payload = const {}]) {
    onVideo!({
      'id': controller.current?.id ?? 'guest$number',
      'kind': kind,
      ...payload,
    });
  }

  void roster() => emit('groupPeers', {
    'number': number,
    'peers': room.keys.where((n) => n != number).toList(),
  });
  @override
  Future<Object?> video(String method, List<Object> args) async {
    if (method == 'VideoIce') return <Object>[];
    if (method == 'GroupVideoSignal') {
      room[args[1]]?.emit('groupSignal', {
        'peer': number,
        'type': args[2],
        'data': args[3],
      });
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('three real WebRTC endpoints share synthetic audio and video, then one leaves', () async {
    final room = <int, _Endpoint>{};
    for (final n in [1, 2, 3]) {
      final endpoint = room[n] = _Endpoint(n, room);
      final controller = endpoint.controller;
      addTearDown(controller.dispose);
      if (n == 1) {
        await controller.dialGroup('room', 'Friends', 1);
      } else {
        endpoint.emit('ring', {'peer': 1, 'groupTitle': 'Friends'});
        await controller.accept();
      }
    }
    for (final endpoint in room.values) {
      endpoint.roster();
    }
    bool ready(_Endpoint endpoint) {
      final call = endpoint.controller.current;
      if (call == null ||
          call.phase != VideoPhase.connected ||
          call.participants.length != 2) {
        return false;
      }
      return call.participants.every((n) {
        final stream = call.rendererFor(n)?.srcObject;
        return stream != null &&
            stream.getVideoTracks().isNotEmpty &&
            stream.getAudioTracks().isNotEmpty;
      });
    }

    for (int i = 0; i < 150 && !room.values.every(ready); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    for (final endpoint in room.values) {
      expect(
        ready(endpoint),
        isTrue,
        reason:
            '${endpoint.number}: ${endpoint.controller.notice} ${endpoint.controller.current?.phase}',
      );
    }
    final original = room[2]!.controller.current!.rendererFor(3);
    final controller = room[2]!.controller;
    final call = controller.current!;
    expect(call.cameraIds.length, greaterThanOrEqualTo(2));
    final firstId =
        call.local!.srcObject!.getVideoTracks().single.getSettings()['deviceId'];
    controller.toggleMicrophone();
    expect(await controller.switchCamera(), isTrue);
    final second = call.local!.srcObject!.getVideoTracks().single;
    expect(second.getSettings()['deviceId'], isNot(firstId));
    expect(call.capture!.getAudioTracks().single.enabled, isFalse);
    expect(room.values.every(ready), isTrue);
    expect(await controller.switchCamera(), isTrue);
    expect(
      call.local!.srcObject!.getVideoTracks().single.getSettings()['deviceId'],
      firstId,
    );
    expect(room.values.every(ready), isTrue);
    await room.remove(1)!.controller.hangUp();
    for (final endpoint in room.values) {
      endpoint.roster();
    }
    for (final endpoint in room.values) {
      await endpoint.controller.current!.work;
      expect(endpoint.controller.current!.participants, hasLength(1));
      expect(endpoint.controller.current!.rendererFor(1), isNull);
    }
    expect(room[2]!.controller.current!.rendererFor(3), same(original));
    for (final endpoint in room.values) {
      await endpoint.controller.hangUp();
    }
  }, skip: !const bool.fromEnvironment('KT_SYNTHETIC_MEDIA'));
}
