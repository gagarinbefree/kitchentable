import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

Future<void> discardCapture(String path) async => web.URL.revokeObjectURL(path);

// MediaRecorder can omit the duration from WebM. Use the recording timer
// for progress until the browser knows the duration.
class RoundPlayback extends ChangeNotifier {
  final _video = web.HTMLVideoElement();
  final _listeners = <StreamSubscription<web.Event>>[];
  String? _url;
  RoundPlayback(this.seconds);
  final int seconds;
  bool get playing => !_video.paused && !_video.ended;
  bool get failed => _video.error != null;
  bool get ready => _video.readyState >= 1;
  double get progress {
    final duration = _video.duration;
    return _video.currentTime /
        (duration.isFinite && duration > 0 ? duration : seconds);
  }

  Future<void> load(Uint8List bytes) async {
    final type = bytes.first == 0x1a ? 'video/webm' : 'video/mp4';
    _url = web.URL.createObjectURL(
      web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: type)),
    );
    _video
      ..setAttribute('playsinline', '')
      ..preload = 'auto'
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.borderRadius = '50%'
      ..style.objectFit = 'cover'
      ..style.pointerEvents = 'none';
    for (final events in [
      _video.onLoadedMetadata,
      _video.onPlay,
      _video.onPause,
      _video.onTimeUpdate,
      _video.onEnded,
      _video.onError,
    ]) {
      _listeners.add(events.listen((_) => notifyListeners()));
    }
    _video.src = _url!;
  }

  Widget frame() => HtmlElementView.fromTagName(
    tagName: 'div',
    onElementCreated: (host) {
      final parent = host as web.HTMLDivElement;
      parent.style.pointerEvents = 'none';
      parent.appendChild(_video);
    },
  );

  Future<void> play() async {
    await _video.play().toDart;
  }

  Future<void> pause() async {
    _video.pause();
  }

  @override
  void dispose() {
    for (final listener in _listeners) {
      listener.cancel();
    }
    _video.pause();
    _video.removeAttribute('src');
    _video.load();
    if (_url != null) web.URL.revokeObjectURL(_url!);
    super.dispose();
  }
}
