import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

import 'photo_validation.dart';
import 'voice_audio.dart';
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

class MicrophoneRecorder implements RoundRecorder {
  final _recorder = AudioRecorder();
  final _pcm = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _stream;
  Future<void>? _opening;
  bool _closed = false, _failed = false;
  @override
  Future<void> start() => _opening = _start();

  Future<void> _start() async {
    if (!await _recorder.hasPermission()) {
      throw const FormatException('Разрешите доступ к микрофону.');
    }
    if (_closed) return;
    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: voiceSampleRate,
        numChannels: 1,
      ),
    );
    _stream = stream.listen((bytes) {
      final remaining = maxVoiceBytes - _pcm.length;
      if (remaining > 0 && !_closed) {
        _pcm.add(
          Uint8List.sublistView(bytes, 0, math.min(remaining, bytes.length)),
        );
      }
    }, onError: (Object _) => _failed = true);
  }

  @override
  Widget preview() =>
      const Center(child: Icon(Icons.mic, size: 64, color: Colors.white));

  @override
  Future<Uint8List> stop() async {
    await _recorder.stop();
    if (_failed) throw const FormatException('Запись прервана');
    return voiceWav(_pcm.takeBytes());
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _opening;
      if (await _recorder.isRecording()) await _recorder.cancel();
    } finally {
      await _stream?.cancel();
      _pcm.clear();
      await _recorder.dispose();
    }
  }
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
  const RoundRecording({required this.recorder, this.voice = false, super.key});
  final bool voice;
  final RoundRecorder recorder;
  @override
  State<RoundRecording> createState() => _RoundRecordingState();
}

class _RoundRecordingState extends State<RoundRecording>
    with WidgetsBindingObserver {
  Timer? timer;
  int elapsed = 0;
  int get limit => widget.voice ? maxVoiceSeconds : maxRoundSeconds;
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
      await RoundPlayer.pauseActive();
      if (!mounted || closed) return;
      await widget.recorder.start();
      if (!mounted || closed) return;
      setState(() => recording = true);
      timer = Timer.periodic(const Duration(seconds: 1), (t) {
        setState(() => elapsed = math.min(t.tick, limit));
        if (elapsed >= limit) _finish();
      });
    } catch (e) {
      await _close();
      if (mounted) {
        setState(
          () => failure = e is FormatException
              ? e.message
              : widget.voice
              ? 'Не удалось начать запись. Проверьте доступ к микрофону.'
              : 'Не удалось начать запись. Проверьте доступ к камере и микрофону.',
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
      clip = (
        bytes: bytes,
        seconds: widget.voice ? voiceDuration(bytes) : math.max(1, elapsed),
      );
    } catch (e) {
      failure = e is FormatException
          ? e.message
          : 'Не удалось сохранить запись';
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
      appBar: AppBar(
        title: Text(widget.voice ? 'Голосовое сообщение' : 'Видеокружок'),
      ),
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
                      ? RoundPlayer(
                          clip: draft,
                          draft: true,
                          voice: widget.voice,
                        )
                      : recording
                      ? _Circle(
                          progress: elapsed / limit,
                          child: widget.recorder.preview(),
                        )
                      : const CircularProgressIndicator(),
                ),
              ),
            ),
            if (!widget.voice && (recording || draft != null))
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Отправится весь кадр камеры, включая края за кругом.',
                  textAlign: TextAlign.center,
                ),
              ),
            if (recording)
              Text(
                '●  ${_clock(elapsed)} / ${_clock(limit)}',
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
  static Future<void> pauseActive() async {
    await _RoundPlayerState.active?._pause();
  }

  const RoundPlayer({
    super.key,
    required this.clip,
    this.draft = false,
    this.createPlayback,
    this.voice = false,
    this.ink,
  });
  final bool voice;
  final Color? ink;
  final RoundPlayback Function(int seconds)? createPlayback;
  final RoundClip clip;
  final bool draft;
  @override
  State<RoundPlayer> createState() => _RoundPlayerState();
}

class _RoundPlayerState extends State<RoundPlayer> with WidgetsBindingObserver {
  static _RoundPlayerState? active;
  late RoundPlayback player;
  Future<void>? initialized;
  bool failed = false, loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    player = _create();
    if (!widget.voice) initialized = _load();
  }

  RoundPlayback _create() =>
      widget.createPlayback?.call(widget.clip.seconds) ??
      RoundPlayback(widget.clip.seconds, voice: widget.voice);

  Future<void> _load() async {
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
        player = _create();
        initialized = null;
      }
      await (initialized ??= _load());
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
    if (widget.voice) {
      final ink = widget.ink ?? Theme.of(context).colorScheme.onSurface;
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 300),
        child: Row(
          children: [
            IconButton(
              tooltip: error
                  ? 'Повторить'
                  : playing
                  ? 'Пауза'
                  : 'Прослушать',
              color: ink,
              onPressed: toggle,
              icon: loading
                  ? SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        color: ink,
                        strokeWidth: 2,
                      ),
                    )
                  : Icon(
                      error
                          ? Icons.refresh
                          : playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
            ),
            Expanded(
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                color: ink,
                backgroundColor: ink.withValues(alpha: .22),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _clock(playing ? (duration * (1 - progress)).ceil() : duration),
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: ink),
            ),
            const SizedBox(width: 6),
          ],
        ),
      );
    }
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
