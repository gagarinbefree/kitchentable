import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:kitchentable/video_calls.dart';
import 'package:kitchentable/video_page.dart';
import 'package:material_ui/material_ui.dart';

class _Track extends Fake implements MediaStreamTrack {
  _Track(this.kind);
  @override
  final String kind;
  @override
  String get id => kind;
  @override
  bool enabled = false;
  @override
  Future<void> stop() async {}
}

class _Capture extends Fake implements MediaStream {
  final audio = _Track('audio');
  final video = _Track('video');
  @override
  List<MediaStreamTrack> getAudioTracks() => [audio];
  @override
  List<MediaStreamTrack> getVideoTracks() => [video];
  @override
  List<MediaStreamTrack> getTracks() => [audio, video];
  @override
  Future<void> dispose() async {}
}

void main() {
  const channel = MethodChannel('FlutterWebRTC.Method');
  final button = find.byIcon(Icons.cameraswitch_outlined);
  for (final group in [false, true]) {
    testWidgets('switch lens during a ${group ? "group" : "private"} call', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 520);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pending = Completer<bool>();
      var requests = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        method,
      ) async {
        if (method.method != 'mediaStreamTrackSwitchCamera') return null;
        expect(method.arguments['trackId'], 'video');
        requests++;
        if (requests == 1) return pending.future;
        if (requests == 2) throw PlatformException(code: 'busy');
        return true;
      });
      final controller = VideoController(null);
      addTearDown(controller.dispose);
      final call = controller.current = VideoSession(
        'id',
        2,
        true,
        groupTitle: group ? 'Семья' : null,
      )..phase = VideoPhase.connected;
      if (group) call.participants.addAll([2, 3]);
      final media = _Capture();
      call.capture = media;
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          home: VideoPage(controller: controller, call: call, name: 'Имя'),
        ),
      );
      call.cameraIds = ['front'];
      await show();
      expect(button, findsNothing);
      call.cameraIds = ['front', 'back'];
      await show();
      await tester.tap(button);
      await tester.pump();
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.cameraswitch_outlined),
            )
            .onPressed,
        isNull,
      );
      expect(requests, 1);
      // Android reports whether the new lens faces the user.
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(call.frontCamera, isFalse);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Не удалось переключить камеру'), findsOneWidget);
      expect(call.frontCamera, isFalse);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(call.frontCamera, isTrue);
      expect(media.audio.enabled, isFalse);
      expect(controller.current, same(call));
      expect(find.text('Завершить'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a late switch cannot change the next call', (tester) async {
    final pending = Completer<bool>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      method,
    ) async {
      if (method.method == 'mediaStreamTrackSwitchCamera') {
        return pending.future;
      }
      return null;
    });
    final controller = VideoController(null);
    addTearDown(controller.dispose);
    controller.current = VideoSession('first', 2, true)
      ..phase = VideoPhase.connected
      ..capture = _Capture()
      ..cameraIds = ['front', 'back'];
    final switching = controller.switchCamera();
    await tester.pump();
    expect(await controller.switchCamera(), isFalse);
    await controller.hangUp();
    final next = controller.current = VideoSession('next', 3, true);
    pending.complete(false);
    await tester.pump();
    expect(await switching, isFalse);
    expect(controller.current, same(next));
    expect(next.frontCamera, isTrue);
    expect(next.switchingCamera, isFalse);
  });
}
