import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'photo_validation.dart';
import 'client_platform.dart';
import 'round_playback_io.dart' show discardCapture;
import 'round_recorder.dart';

class StillCamera {
  final _frame = GlobalKey();
  rtc.RTCVideoRenderer? _view;
  rtc.MediaStream? _stream;
  CameraController? _controller;
  List<CameraDescription>? _lenses;

  bool get canSwitch =>
      !isWindowsDesktop &&
      _lenses!.any((c) => c.lensDirection == CameraLensDirection.front) &&
      _lenses!.any((c) => c.lensDirection == CameraLensDirection.back);

  Future<void> open({required bool front}) async {
    if (isWindowsDesktop) {
      final view = _view = rtc.RTCVideoRenderer();
      await view.initialize();
      _stream = await rtc.navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': true,
      });
      view.srcObject = _stream;
      return;
    }
    final lenses = _lenses ??= await availableCameras();
    if (lenses.isEmpty) {
      _lenses = null;
      throw FormatException(strings.cameraNotFound);
    }
    final direction = front
        ? CameraLensDirection.front
        : CameraLensDirection.back;
    final lens = lenses.firstWhere(
      (c) => c.lensDirection == direction,
      orElse: () => lenses.first,
    );
    final controller = CameraController(
      lens,
      ResolutionPreset.veryHigh,
      enableAudio: false,
    );
    _controller = controller;
    await controller.initialize();
  }

  Widget preview() => isWindowsDesktop
      ? RepaintBoundary(
          key: _frame,
          child: rtc.RTCVideoView(
            _view!,
            objectFit: rtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
          ),
        )
      : CameraPreview(_controller!);

  Future<Uint8List> capture() async {
    if (isWindowsDesktop) {
      final frame = _frame.currentContext?.findRenderObject();
      if (frame is! RenderRepaintBoundary ||
          !frame.hasSize ||
          _view!.videoWidth == 0) {
        throw FormatException(strings.theCameraIsNotReadyYetTryAgain);
      }
      final image = await frame.toImage(
        pixelRatio: 1280 / frame.size.longestSide,
      );
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        return Uint8List.sublistView(bytes!);
      } finally {
        image.dispose();
      }
    }
    final file = await _controller!.takePicture();
    try {
      if (await file.length() > maxPhotoSize) {
        throw FormatException(strings.thisPhotoExceeds10MbTakeAnotherPhoto);
      }
      return await file.readAsBytes();
    } finally {
      await discardCapture(file.path);
    }
  }

  Future<void> close() async {
    final stream = _stream;
    final view = _view;
    _stream = null;
    _view = null;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await track.stop();
      }
      await stream.dispose();
    }
    await view?.dispose();
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }
}

class CameraRecorder implements RoundRecorder {
  CameraController? _camera;
  bool _closed = false;
  Future<void>? _opening;
  @override
  Future<void> prepare() => _opening = _prepare();

  Future<void> _prepare() async {
    _closed = false;
    final cameras = await availableCameras();
    if (_closed) return;
    if (cameras.isEmpty) throw FormatException(strings.cameraNotFound);
    final lens = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.front,
      orElse: () => cameras.first,
    );
    final camera = CameraController(
      lens,
      ResolutionPreset.medium,
      enableAudio: true,
      videoBitrate: 750000,
      audioBitrate: 64000,
    );
    _camera = camera;
    await camera.initialize();
  }

  @override
  Future<void> start() => _opening = _camera!.startVideoRecording();

  @override
  Widget preview() {
    final camera = _camera!;
    final size = camera.value.previewSize!;
    final landscape = camera.value.deviceOrientation.name.startsWith(
      'landscape',
    );
    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: landscape ? size.width : size.height,
        height: landscape ? size.height : size.width,
        child: CameraPreview(camera),
      ),
    );
  }

  @override
  Future<Uint8List> stop() async {
    final capture = await _camera!.stopVideoRecording();
    try {
      if (await capture.length() > maxPhotoSize) {
        throw FormatException(strings.thisVideoExceeds10MbRecordAShorter);
      }
      final bytes = await capture.readAsBytes();
      validateCapture(bytes);
      return bytes;
    } finally {
      await discardCapture(capture.path);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _opening;
    } catch (_) {
      /* Permission or device failure. */
    }
    final camera = _camera;
    _camera = null;
    if (camera == null) return;
    try {
      if (camera.value.isRecordingVideo) {
        final file = await camera.stopVideoRecording();
        await discardCapture(file.path);
      }
    } finally {
      await camera.dispose();
    }
  }
}
