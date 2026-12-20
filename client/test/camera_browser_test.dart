@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_size_getter/image_size_getter.dart';
import 'package:kitchentable/camera_web.dart';
import 'package:kitchentable/photo_validation.dart';
import 'package:web/web.dart' as web;

void main() {
  late web.HTMLCanvasElement canvas;
  late web.CanvasRenderingContext2D brush;
  late Timer frames;
  late List<web.MediaStream> streams;
  setUp(() {
    canvas = web.HTMLCanvasElement()
      ..width = 360
      ..height = 640;
    brush = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    streams = [];
    frames = Timer.periodic(const Duration(milliseconds: 40), (timer) {
      brush.fillStyle = (timer.tick.isEven ? 'blue' : 'red').toJS;
      brush.fillRect(0, 0, canvas.width, canvas.height);
    });
  });
  tearDown(() {
    frames.cancel();
    for (final stream in streams) {
      for (final track in stream.getTracks().toDart) {
        track.stop();
      }
    }
  });
  Future<web.MediaStream> open(bool front, bool audio) async {
    final stream = canvas.captureStream(25);
    streams.add(stream);
    return stream;
  }

  test(
    'portrait preview keeps the full photo, switches once and releases tracks',
    () async {
      final camera = StillCamera(request: open);
      addTearDown(camera.close);
      await camera.open(front: true);
      expect(streams, hasLength(1));
      expect(camera.video.videoWidth, 360);
      expect(camera.video.videoHeight, 640);
      expect(camera.video.style.objectFit, 'contain');
      expect(camera.video.playsInline, isTrue);
      final bytes = await camera.capture();
      validatePhoto(bytes);
      final size = ImageSizeGetter.getSizeResult(MemoryInput(bytes)).size;
      expect([size.width, size.height], [360, 640]);
      await camera.close();
      expect(streams.single.getVideoTracks().toDart.single.readyState, 'ended');
      await camera.open(front: false);
      expect(streams, hasLength(2));
      expect(camera.video.style.transform, isNot('scaleX(-1)'));
    },
  );

  test('round preview fills the circle and MediaRecorder produces a clip only after start', () async {
    final camera = CameraRecorder(request: open);
    addTearDown(camera.close);
    await camera.prepare();
    expect(camera.video.style.objectFit, 'cover');
    expect(camera.video.style.borderRadius, '50%');
    await camera.start();
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final bytes = await camera.stop();
    expect(bytes.length, greaterThan(512));
    await camera.close();
    expect(streams.single.getVideoTracks().toDart.single.readyState, 'ended');
  });

  test(
    'temporary device error retries once and permission denial never retries',
    () async {
      var count = 0;
      final camera = StillCamera(
        request: (front, audio) async {
          if (++count == 1) throw web.DOMException('busy', 'NotReadableError');
          return open(front, audio);
        },
      );
      addTearDown(camera.close);
      await camera.open(front: true);
      expect(count, 2);
      await camera.close();
      final denied = StillCamera(
        request: (front, audio) async {
          count++;
          throw web.DOMException('denied', 'NotAllowedError');
        },
      );
      await expectLater(denied.open(front: false), throwsFormatException);
      expect(count, 3);
    },
  );

  test('closing during permission prompt releases a late stream', () async {
    final pending = Completer<web.MediaStream>();
    final camera = CameraRecorder(request: (_, _) => pending.future);
    final preparing = camera.prepare();
    await camera.close();
    pending.complete(await open(true, true));
    await preparing;
    expect(streams.single.getVideoTracks().toDart.single.readyState, 'ended');
  });
}
