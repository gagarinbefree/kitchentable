import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import 'photo_validation.dart';
import 'round_playback_io.dart'
    if (dart.library.js_interop) 'round_playback_web.dart';

typedef RoundClip = ({Uint8List bytes, int seconds});
String _clock(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

void validateCapture(Uint8List bytes) {
  // A stopped MediaRecorder can return only the WebM header.
  if (bytes.length < 512) {
    throw const FormatException('Нет видеокадров. Повторите запись.');
  }
}

abstract interface class RoundRecorder {
  Future<void> start();
  Widget preview();
  Future<Uint8List> stop();
  Future<void> close();
}

class CameraRecorder implements RoundRecorder {
  CameraController? _camera;
  bool _closed = false;
  Future<void>? _opening;
  @override
  Future<void> start() => _opening = _start();

  Future<void> _start() async {
    final cameras = await availableCameras();
    if (_closed) return;
    if (cameras.isEmpty) throw const FormatException('Камера не найдена');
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
    if (!_closed) await camera.startVideoRecording();
  }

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
        throw const FormatException('Видео больше 10 МБ. Запишите короче.');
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

class RoundRecording extends StatefulWidget {
  const RoundRecording({required this.recorder, super.key});
  final RoundRecorder recorder;
  @override
  State<RoundRecording> createState() => _RoundRecordingState();
}

class _RoundRecordingState extends State<RoundRecording>
    with WidgetsBindingObserver {
  Timer? timer;
  int elapsed = 0;
  RoundClip? clip;
  String? failure;
  bool recording = false, stopping = false, closed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  Future<void> _start() async {
    try {
      await widget.recorder.start();
      if (!mounted || closed) return;
      setState(() => recording = true);
      timer = Timer.periodic(const Duration(seconds: 1), (t) {
        setState(() => elapsed = math.min(t.tick, maxRoundSeconds));
        if (elapsed >= maxRoundSeconds) _finish();
      });
    } catch (e) {
      await _close();
      if (mounted) {
        setState(
          () => failure = e is FormatException ? e.message : 'Не удалось начать запись. Проверьте доступ к камере и микрофону.',
        );
      }
    }
  }

  Future<void> _close() async {
    timer?.cancel();
    if (closed) return;
    closed = true;
    try {
      await widget.recorder.close();
    } catch (_) {
      /* Device already closed. */
    }
  }

  Future<void> _finish() async {
    if (!recording || stopping || closed) return;
    timer?.cancel();
    setState(() {
      recording = false;
      stopping = true;
    });
    try {
      final bytes = await widget.recorder.stop();
      clip = (bytes: bytes, seconds: math.max(1, elapsed));
    } catch (e) {
      failure = e is FormatException ? e.message : 'Не удалось сохранить видео';
    } finally {
      await _close();
      if (mounted) setState(() => stopping = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            (recording && state == AppLifecycleState.inactive)) &&
        !closed &&
        !stopping) {
      _close();
      setState(() {
        recording = false;
        failure = 'Запись прервана';
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!stopping) _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final draft = clip;
    return Scaffold(
      appBar: AppBar(title: const Text('Видеокружок')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: failure != null
                      ? Text(failure!, textAlign: TextAlign.center)
                      : stopping
                      ? const CircularProgressIndicator()
                      : draft != null
                      ? RoundPlayer(clip: draft, draft: true)
                      : recording
                      ? _Circle(
                          progress: elapsed / maxRoundSeconds,
                          child: widget.recorder.preview(),
                        )
                      : const CircularProgressIndicator(),
                ),
              ),
            ),
            if (recording || draft != null)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Отправится весь кадр камеры, включая края за кругом.',
                  textAlign: TextAlign.center,
                ),
              ),
            if (recording)
              Text(
                '●  ${_clock(elapsed)} / ${_clock(maxRoundSeconds)}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 16,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Отмена'),
                  ),
                  if (recording)
                    IconButton.filled(
                      tooltip: 'Остановить запись',
                      iconSize: 36,
                      onPressed: _finish,
                      icon: const Icon(Icons.stop_rounded),
                    ),
                  if (draft != null && !stopping)
                    FilledButton.icon(
                      onPressed: () => Navigator.pop(context, draft),
                      icon: const Icon(Icons.send),
                      label: const Text('Отправить'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Circle extends StatelessWidget {
  const _Circle({required this.progress, required this.child});
  final double progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 380, maxHeight: 380),
    child: AspectRatio(
      aspectRatio: 1,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.all(5),
            child: ClipOval(
              child: ColoredBox(color: Colors.black, child: child),
            ),
          ),
          IgnorePointer(
            child: CircularProgressIndicator(
              value: progress.clamp(0, 1),
              backgroundColor: Theme.of(context).colorScheme.outlineVariant,
              strokeWidth: 3,
            ),
          ),
        ],
      ),
    ),
  );
}

class RoundPlayer extends StatefulWidget {
  const RoundPlayer({
    super.key,
    required this.clip,
    this.draft = false,
    this.createPlayback = RoundPlayback.new,
  });
  final RoundPlayback Function(int seconds) createPlayback;
  final RoundClip clip;
  final bool draft;
  @override
  State<RoundPlayer> createState() => _RoundPlayerState();
}

class _RoundPlayerState extends State<RoundPlayer> with WidgetsBindingObserver {
  static _RoundPlayerState? active;
  late RoundPlayback player;
  late Future<void> initialized;
  bool failed = false, loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    initialized = _load();
  }

  Future<void> _load() async {
    player = widget.createPlayback(widget.clip.seconds);
    try {
      await player.load(widget.clip.bytes);
    } catch (_) {
      failed = true;
    }
    if (mounted) setState(() {});
  }

  // Keep the control and diameter stable across transient decoder and buffering events.
  bool get isPlaying =>
      active == this && !failed && !player.failed && !player.completed;

  Future<void> _pause() async {
    if (active == this) setState(() => active = null);
    await player.pause();
  }

  Future<void> toggle() async {
    if (loading) return;
    if (isPlaying) {
      await _pause();
      return;
    }
    if (active != this) await active?._pause();
    if (!mounted) return;
    active = this;
    setState(() => loading = true);
    try {
      if (failed || player.failed) {
        player.dispose();
        failed = false;
        initialized = _load();
      }
      await initialized;
      if (mounted && active == this && !failed) await player.play();
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && active == this) {
      unawaited(_pause());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (active == this) active = null;
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: player,
      builder: (_, _) => controls(player),
    );
  }

  Widget controls(RoundPlayback video) {
    final playing = isPlaying;
    final error = failed || video.failed;
    final progress = video.progress.clamp(0.0, 1.0);
    final duration = widget.clip.seconds;
    final diameter = widget.draft ? 380.0 : 220.0;
    final compact = !playing && !widget.draft;
    return SizedBox.square(
      dimension: playing ? diameter : diameter / 2,
      child: Tooltip(
        message: playing ? 'Пауза' : 'Воспроизвести кружочек',
        child: GestureDetector(
          onTap: toggle,
          behavior: HitTestBehavior.opaque,
          child: _Circle(
            progress: progress,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: Theme.of(context).colorScheme.primaryContainer,
                ),
                if (video.ready &&
                    !error &&
                    (playing || (progress > 0 && progress < 1)))
                  IgnorePointer(child: video.frame())
                else if (video.poster case final image?)
                  Image.memory(image, fit: BoxFit.cover, gaplessPlayback: true),
                if (!playing)
                  Center(
                    child: loading
                        ? const CircularProgressIndicator()
                        : DecoratedBox(
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black54,
                            ),
                            child: Icon(
                              error ? Icons.refresh : Icons.play_arrow_rounded,
                              size: compact ? 34 : 56,
                              color: Colors.white,
                            ),
                          ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: compact ? 9 : 18,
                  child: Center(
                    child: Container(
                      color: Colors.black54,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          error
                              ? 'Повторить'
                              : _clock(
                                  playing
                                      ? (duration * (1 - progress)).ceil()
                                      : duration,
                                ),
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 11 : 14,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
