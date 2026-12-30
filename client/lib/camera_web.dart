import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import 'localization.dart';
import 'photo_validation.dart';
import 'round_recorder.dart';

typedef CameraRequest = Future<web.MediaStream> Function(
  bool front,
  bool audio,
);

// Ask for the selected lens directly. Probing every camera opens several
// consecutive streams on devices that may still be releasing the last one.
Future<web.MediaStream> _request(bool front, bool audio) => web
    .window
    .navigator
    .mediaDevices
    .getUserMedia(
      web.MediaStreamConstraints(
        audio: audio.toJS,
        video: {
          'facingMode': {'ideal': front ? 'user' : 'environment'},
          'width': {'ideal': audio ? 640 : 1920},
          'height': {'ideal': audio ? 480 : 1080},
        }.jsify()!,
      ),
    )
    .toDart;

void _release(web.MediaStream stream) {
  for (final track in stream.getTracks().toDart) {
    track.stop();
  }
}

extension on web.MediaTrackSettings {
  @JS('facingMode')
  external String? get facing;
}

abstract class _Camera {
  _Camera(this._requestStream);
  final CameraRequest _requestStream;
  int _revision = 0;
  web.MediaStream? _stream;
  late web.HTMLVideoElement video;
  bool _mirror = false;

  Future<void> _open(bool front, bool audio) async {
    final revision = ++_revision;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (revision != _revision) return;
      try {
        final stream = await _requestStream(front, audio);
        if (revision != _revision) {
          _release(stream);
          return;
        }
        video = web.HTMLVideoElement();
        _stream = stream;
        final facing = stream
            .getVideoTracks()
            .toDart
            .first
            .getSettings()
            .facing;
        _mirror = facing == 'user' || (facing != 'environment' && front);
        video
          ..muted = true
          ..playsInline = true
          ..autoplay = true;
        // The stream is already oriented by the browser. Keep the platform
        // view at its final size and let the video fit the actual frame.
        video.style
          ..display = 'block'
          ..width = '100%'
          ..height = '100%'
          ..pointerEvents = 'none'
          ..objectFit = audio ? 'cover' : 'contain'
          ..borderRadius = audio ? '50%' : '0'
          ..transform = _mirror ? 'scaleX(-1)' : 'none';
        video.srcObject = stream;
        await video.play().toDart.timeout(const Duration(seconds: 6));
        return;
      } catch (e) {
        if (revision != _revision) return;
        _detach();
        final reason = e is TimeoutException ? 'TimeoutError' : _errorName(e);
        if (attempt == 0 &&
            const {
              'AbortError',
              'NotReadableError',
              'TimeoutError',
            }.contains(reason)) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
          continue;
        }
        throw FormatException(switch (reason) {
          'NotAllowedError' || 'SecurityError' =>
            audio
                ? strings.allowCameraAndMicrophoneAccessInSiteSettings
                : strings.allowCameraAccessInSiteSettings,
          'NotFoundError' =>
            audio
                ? strings.cameraOrMicrophoneNotFound
                : strings.cameraNotFoundDetail,
          _ => strings.cameraUnavailableCloseOtherAppsUsingTheCamera,
        });
      }
    }
  }

  String _errorName(Object error) {
    if (error is Error || error is Exception) return '';
    final js = error as JSAny;
    return js.isA<web.DOMException>() ? (js as web.DOMException).name : '';
  }

  Widget preview() => SizedBox.expand(
    child: HtmlElementView.fromTagName(
      key: ObjectKey(video),
      tagName: 'div',
      onElementCreated: (element) {
        final host = element as web.HTMLDivElement;
        host.style
          ..height = '100%'
          ..width = '100%'
          ..overflow = 'hidden'
          ..pointerEvents = 'none';
        host.appendChild(video);
      },
    ),
  );

  void _detach() {
    final stream = _stream;
    if (stream == null) return;
    _stream = null;
    _release(stream);
    video.pause();
    video.srcObject = null;
    video.remove();
  }

  Future<void> close() async {
    _revision++;
    _detach();
  }
}

class StillCamera extends _Camera {
  StillCamera({CameraRequest request = _request}) : super(request);
  bool _canSwitch = false;
  bool get canSwitch => _canSwitch;

  Future<void> open({required bool front}) async {
    await _open(front, false);
    if (_stream == null) return;
    try {
      final devices = await web.window.navigator.mediaDevices
          .enumerateDevices()
          .toDart
          .timeout(const Duration(seconds: 2));
      _canSwitch =
          devices.toDart.where((d) => d.kind == 'videoinput').length > 1;
    } catch (_) {
      // Lens switching by facingMode still works without a device list.
      _canSwitch = true;
    }
  }

  Future<Uint8List> capture() async {
    final width = video.videoWidth, height = video.videoHeight;
    if (width <= 0 || height <= 0) {
      throw FormatException(strings.noFrameCapturedTryAgain);
    }
    final canvas = web.HTMLCanvasElement()
      ..width = width
      ..height = height;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    if (_mirror) {
      context.translate(width, 0);
      context.scale(-1, 1);
    }
    context.drawImage(video, 0, 0);
    final image = Completer<web.Blob?>();
    canvas.toBlob(
      ((web.Blob? blob) => image.complete(blob)).toJS,
      'image/jpeg',
      0.94.toJS,
    );
    final jpeg = await image.future.timeout(const Duration(seconds: 8));
    if (jpeg == null || jpeg.size > maxPhotoSize) {
      throw FormatException(strings.couldNotSaveAPhotoUnder10Mb);
    }
    return (await jpeg.arrayBuffer().toDart).toDart.asUint8List();
  }
}

class CameraRecorder extends _Camera implements RoundRecorder {
  CameraRecorder({CameraRequest request = _request}) : super(request);
  web.MediaRecorder? _recorder;
  final _parts = <web.Blob>[];
  late Completer<bool> _finished;

  @override
  Future<void> prepare() => _open(true, true);

  @override
  Future<void> start() async {
    final stream = _stream;
    if (stream == null || !stream.active) {
      throw FormatException(strings.theCameraIsOff);
    }
    final recorder = _recorder = web.MediaRecorder(
      stream,
      web.MediaRecorderOptions(
        videoBitsPerSecond: 750000,
        audioBitsPerSecond: 64000,
      ),
    );
    final finished = _finished = Completer<bool>();
    recorder
      ..ondataavailable = ((web.BlobEvent event) {
        if (_recorder == recorder && event.data.size > 0) {
          _parts.add(event.data);
        }
      }).toJS
      ..onstop = ((web.Event _) {
        if (!finished.isCompleted) finished.complete(true);
      }).toJS
      ..onerror = ((web.Event _) {
        if (!finished.isCompleted) finished.complete(false);
      }).toJS
      ..start();
  }

  @override
  Future<Uint8List> stop() async {
    final recorder = _recorder!;
    if (recorder.state != 'inactive') recorder.stop();
    if (!await _finished.future.timeout(const Duration(seconds: 8))) {
      throw FormatException(strings.recordingInterrupted);
    }
    final blob = web.Blob(_parts.toJS);
    if (blob.size > maxPhotoSize) {
      throw FormatException(strings.thisVideoExceeds10MbRecordAShorter);
    }
    final bytes = (await blob.arrayBuffer().toDart).toDart.asUint8List();
    validateCapture(bytes);
    return bytes;
  }

  @override
  Future<void> close() async {
    final recorder = _recorder;
    _recorder = null;
    try {
      if (recorder != null) {
        recorder.ondataavailable = null;
        recorder.onstop = null;
        recorder.onerror = null;
        if (recorder.state != 'inactive') recorder.stop();
      }
    } finally {
      _parts.clear();
      await super.close();
    }
  }
}
