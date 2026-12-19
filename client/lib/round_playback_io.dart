import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

Future<void> discardCapture(String path) async {
  final file = File(path);
  if (await file.exists()) await file.delete();
}

class RoundPlayback extends ChangeNotifier {
  RoundPlayback(int seconds, {this.voice = false});
  final bool voice;
  VideoPlayerController? _video;
  File? _file;
  bool _closed = false;
  Uint8List? poster;
  Future<void> _extractPoster(File file) async {
    try {
      final image = await const MethodChannel('kitchentable/round-poster')
          .invokeMethod<Uint8List>('extract', file.path);
      if (!_closed && image != null) {
        poster = image;
        notifyListeners();
      }
    } catch (_) {
      // Keep the fallback cover if the device cannot extract a frame.
    }
  }

  bool get completed => _video?.value.isCompleted ?? false;
  bool get playing => _video?.value.isPlaying ?? false;
  bool get failed => _video?.value.hasError ?? false;
  bool get ready => _video?.value.isInitialized ?? false;
  double get progress {
    final value = _video?.value;
    if (value == null || value.duration.inMilliseconds <= 0) return 0;
    return value.position.inMilliseconds / value.duration.inMilliseconds;
  }

  Future<void> load(Uint8List bytes) async {
    final folder = await (await getTemporaryDirectory()).createTemp('round-');
    final ext = voice
        ? 'wav'
        : bytes.first == 0x1a
        ? 'webm'
        : 'mp4';
    final file = File('${folder.path}/message.$ext');
    _file = file;
    try {
      await file.writeAsBytes(bytes);
      if (_closed) return;
      if (!voice) unawaited(_extractPoster(file));
      final video = VideoPlayerController.file(file);
      _video = video;
      await video.initialize();
      if (!_closed) video.addListener(notifyListeners);
    } catch (_) {
      if (_video == null) await _clearFile();
      rethrow;
    } finally {
      if (_closed && _video == null) await _clearFile();
    }
  }

  Widget frame() {
    final video = _video!;
    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox.fromSize(
        size: video.value.size,
        child: VideoPlayer(video),
      ),
    );
  }

  Future<void> play() => _video!.play();
  Future<void> pause() async {
    await _video?.pause();
  }

  Future<void> _clearFile() async {
    final file = _file;
    _file = null;
    if (file == null) return;
    try {
      await discardCapture(file.path);
      await file.parent.delete();
    } on FileSystemException {
      // Android may already have cleared the cache.
    }
  }

  Future<void> _release() async {
    try {
      await _video?.dispose();
    } finally {
      await _clearFile();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _video?.removeListener(notifyListeners);
    if (_video != null) _release();
    super.dispose();
  }
}
