import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

Future<void> discardCapture(String path) async => web.URL.revokeObjectURL(path);

// MediaRecorder can omit the duration from WebM. Use the recording timer
// for progress until the browser knows the duration.
class RoundPlayback extends ChangeNotifier {
  Uint8List? poster;
  web.HTMLVideoElement? _probe;

  Future<void> _extractPoster(String url, bool webm) async {
    final probe = web.HTMLVideoElement()
      ..muted = true
      ..setAttribute('playsinline', '')
      ..preload = 'auto';
    _probe = probe;
    const wait = Duration(seconds: 3);
    final canvas = web.HTMLCanvasElement()
      ..width = 320
      ..height = 320;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    bool capture() {
      if (_probe != probe) return true;
      if (probe.readyState < 2) return false;
      final width = probe.videoWidth, height = probe.videoHeight;
      final side = math.min(width, height);
      if (side == 0) return false;
      context.drawImage(
        probe,
        (width - side) / 2,
        (height - side) / 2,
        side,
        side,
        0,
        0,
        320,
        320,
      );
      final pixels = context.getImageData(80, 80, 160, 160).data.toDart;
      var lit = 0;
      for (var i = 0; i < pixels.length; i += 4) {
        if (pixels[i] * 3 + pixels[i + 1] * 6 + pixels[i + 2] >= 240) lit++;
      }
      if (lit * 10 < 160 * 160) return false;
      poster = base64Decode(canvas.toDataURL('image/jpeg').split(',').last);
      notifyListeners();
      return true;
    }

    try {
      final loaded = probe.onLoadedData.first.timeout(wait);
      probe.src = url;
      await loaded;
      if (capture()) return;
      // Chrome can advertise seekable ranges on an unindexed MediaRecorder
      // WebM without ever completing a seek. Read it sequentially instead.
      if (!webm &&
          probe.duration.isFinite &&
          probe.duration > 0 &&
          probe.seekable.length > 0) {
        for (final fraction in [.1, .3, .5, .7, .9]) {
          final seek = probe.onSeeked.first.timeout(wait);
          probe.currentTime = probe.duration * fraction;
          await seek;
          if (capture()) return;
        }
      } else {
        // Recorder WebM may have no seek index. Decode a short muted sample.
        probe.playbackRate = 3;
        await probe.play().toDart.timeout(wait);
        for (var i = 0; i < 12 && !probe.ended; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          if (capture()) return;
        }
      }
    } catch (_) {
      // If seeking is unavailable retain the colored cover.
    } finally {
      if (_probe == probe) _releaseProbe();
    }
  }

  void _releaseProbe() {
    _probe?.pause();
    _probe?.removeAttribute('src');
    _probe?.load();
    _probe = null;
  }

  final _video = web.HTMLVideoElement();
  final _listeners = <StreamSubscription<web.Event>>[];
  String? _url;
  RoundPlayback(this.seconds, {this.voice = false});
  final bool voice;
  final int seconds;
  bool get completed => _video.ended;
  bool get playing => !_video.paused && !_video.ended;
  bool get failed => _video.error != null;
  bool get ready => _video.readyState >= 1;
  double get progress {
    final duration = _video.duration;
    return _video.currentTime /
        (duration.isFinite && duration > 0 ? duration : seconds);
  }

  Future<void> load(Uint8List bytes) async {
    final type = voice
        ? 'audio/wav'
        : bytes.first == 0x1a
        ? 'video/webm'
        : 'video/mp4';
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
    if (!voice && bytes.length >= 512) {
      unawaited(_extractPoster(_url!, type == 'video/webm'));
    }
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
    _releaseProbe();
    _video.pause();
    _video.removeAttribute('src');
    _video.load();
    if (_url != null) web.URL.revokeObjectURL(_url!);
    super.dispose();
  }
}
