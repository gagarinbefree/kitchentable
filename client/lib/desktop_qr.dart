import 'dart:async';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zxing2/qrcode.dart' as zxing;

String? decodeDesktopQr((int, int, Int32List) frame) {
  final (width, height, pixels) = frame;
  final source = zxing.RGBLuminanceSource(width, height, pixels);
  try {
    final image = zxing.BinaryBitmap(zxing.HybridBinarizer(source));
    return zxing.QRCodeReader().decode(image).text;
  } on Exception {
    return null;
  }
}

class DesktopQr extends StatefulWidget {
  const DesktopQr({required this.onCode, super.key});
  final Future<void> Function(String) onCode;

  @override
  State<DesktopQr> createState() => _DesktopQrState();
}

class _DesktopQrState extends State<DesktopQr> {
  final _camera = RTCVideoRenderer();
  final _frame = GlobalKey();
  MediaStream? _stream;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _camera.initialize();
      if (!mounted) return;
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': true,
      });
      if (!mounted) {
        await _close(stream);
        return;
      }
      _camera.srcObject = stream;
      setState(() => _stream = stream);
      while (mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 450));
        if (!mounted || _busy) continue;
        final boundary = _frame.currentContext?.findRenderObject();
        if (boundary is! RenderRepaintBoundary || !boundary.hasSize) continue;
        // Avoid captureFrame(), which writes a copy of the login QR to disk.
        try {
          final image = await boundary.toImage(
            pixelRatio: 720 / boundary.size.width,
          );
          await _read(image);
        } on Exception {
          // A frame may be unavailable while the window is minimized.
        }
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _notice = 'Камера недоступна. Выберите изображение с QR-кодом.',
        );
      }
    }
  }

  Future<void> _read(ui.Image image, {bool file = false}) async {
    final width = image.width;
    final height = image.height;
    ByteData? data;
    try {
      data = await image.toByteData();
    } finally {
      image.dispose();
    }
    if (!mounted || data == null || (!file && _busy)) return;
    final value = await compute(decodeDesktopQr, (
      width,
      height,
      Int32List.sublistView(data),
    ));
    if (!mounted || (!file && _busy)) return;
    if (value == null) {
      if (file) setState(() => _notice = 'На изображении не найден QR-код.');
      return;
    }
    _busy = true;
    try {
      await widget.onCode(value);
    } finally {
      _busy = false;
    }
  }

  Future<void> _choose() async {
    if (_busy) return;
    _busy = true;
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'QR', extensions: ['png', 'jpg', 'jpeg', 'webp']),
        ],
      );
      if (file == null || !mounted) return;
      if (await file.length() > 10 * 1024 * 1024) throw const FormatException();
      final codec = await ui.instantiateImageCodec(
        await file.readAsBytes(),
        targetWidth: 960,
        allowUpscaling: false,
      );
      try {
        await _read((await codec.getNextFrame()).image, file: true);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'Не удалось прочитать изображение.');
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _close(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      await track.stop();
    }
    await stream.dispose();
  }

  @override
  void dispose() {
    final stream = _stream;
    if (stream != null) unawaited(_close(stream));
    unawaited(_camera.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (_stream != null)
        AspectRatio(
          aspectRatio: 16 / 9,
          child: RepaintBoundary(key: _frame, child: RTCVideoView(_camera)),
        ),
      if (_notice != null) Text(_notice!),
      OutlinedButton.icon(
        onPressed: _choose,
        icon: const Icon(Icons.image_outlined),
        label: const Text('Выбрать изображение с QR-кодом'),
      ),
    ],
  );
}
