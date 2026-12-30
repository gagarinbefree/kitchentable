import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

import 'localization.dart';
import 'activity_bar.dart';
import 'photo_validation.dart';
import 'voice_audio.dart';
import 'round_playback_io.dart'
    if (dart.library.js_interop) 'round_playback_web.dart';

import 'round_recorder.dart';

export 'round_recorder.dart';
export 'camera_io.dart'
    if (dart.library.js_interop) 'camera_web.dart'
    show CameraRecorder;

typedef RoundClip = ({Uint8List bytes, int seconds});
String _clock(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

class MicrophoneRecorder implements RoundRecorder {
  AudioRecorder? _recorder;
  final _pcm = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _stream;
  Future<void>? _opening;
  bool _closed = false, _failed = false;
  @override
  Future<void> prepare() async {}

  @override
  Future<void> start() => _opening = _start();

  Future<void> _start() async {
    final recorder = _recorder = AudioRecorder();
    if (!await recorder.hasPermission()) {
      throw FormatException(strings.allowMicrophoneAccess);
    }
    if (_closed) return;
    final stream = await recorder.startStream(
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
    await _recorder!.stop();
    if (_failed) throw FormatException(strings.recordingInterrupted);
    return voiceWav(_pcm.takeBytes());
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final recorder = _recorder;
    if (recorder == null) return;
    try {
      await _opening;
      if (await recorder.isRecording()) await recorder.cancel();
    } finally {
      await _stream?.cancel();
      _pcm.clear();
      await recorder.dispose();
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

enum _Phase { preparing, ready, starting, recording, stopping, suspended, done }

class _RoundRecordingState extends State<RoundRecording>
    with WidgetsBindingObserver {
  Timer? timer;
  int elapsed = 0;
  int get limit => widget.voice ? maxVoiceSeconds : maxRoundSeconds;
  RoundClip? clip;
  String? failure;
  _Phase phase = _Phase.preparing;
  bool closed = false;
  Future<void>? _releasing;
  bool get recording => phase == _Phase.recording;
  bool get stopping => phase == _Phase.stopping;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prepare();
  }

  Future<void> _prepare() async {
    try {
      await widget.recorder.prepare();
      if (mounted && !closed) setState(() => phase = _Phase.ready);
    } catch (e) {
      await _fail(e);
    }
  }

  Future<void> _reopen() async {
    if (phase != _Phase.suspended && phase != _Phase.done) return;
    setState(() {
      phase = _Phase.preparing;
      failure = null;
      elapsed = 0;
    });
    await _releasing;
    if (!mounted || phase != _Phase.preparing) return;
    closed = false;
    await _prepare();
  }

  Future<void> _start() async {
    if (closed || phase != _Phase.ready) return;
    setState(() => phase = _Phase.starting);
    try {
      await RoundPlayer.pauseActive();
      if (!mounted || closed) return;
      await widget.recorder.start();
      if (!mounted || closed) return;
      setState(() => phase = _Phase.recording);
      timer = Timer.periodic(const Duration(seconds: 1), (t) {
        setState(() => elapsed = math.min(t.tick, limit));
        if (elapsed >= limit) _finish();
      });
    } catch (e) {
      await _fail(e);
    }
  }

  Future<void> _fail(Object e) async {
    if (closed) return;
    await _close();
    if (!mounted) return;
    setState(() {
      phase = _Phase.done;
      failure = e is FormatException
          ? e.message
          : widget.voice
          ? strings.couldNotStartRecordingCheckMicrophonePermissions
          : strings.couldNotStartRecordingCheckCameraAndMicrophone;
    });
  }

  Future<void> _close() async {
    timer?.cancel();
    if (closed) return;
    closed = true;
    // On resume, wait until the previous device is fully released.
    _releasing = Future<void>.sync(widget.recorder.close)
        .catchError((Object _) {
          // The OS may already have released it.
        });
    await _releasing;
  }

  Future<void> _finish() async {
    if (!recording || stopping || closed) return;
    timer?.cancel();
    setState(() => phase = _Phase.stopping);
    try {
      final bytes = await widget.recorder.stop();
      clip = (
        bytes: bytes,
        seconds: widget.voice ? voiceDuration(bytes) : math.max(1, elapsed),
      );
    } catch (e) {
      failure = e is FormatException
          ? e.message
          : strings.couldNotSaveRecording;
    } finally {
      await _close();
      if (mounted) setState(() => phase = _Phase.done);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.voice &&
        phase == _Phase.suspended &&
        state == AppLifecycleState.resumed) {
      _reopen();
      return;
    }
    if (!widget.voice &&
        phase == _Phase.ready &&
        (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      setState(() => phase = _Phase.suspended);
      _close();
      return;
    }
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            (recording && state == AppLifecycleState.inactive)) &&
        !(widget.voice && phase == _Phase.ready) &&
        !closed &&
        !stopping) {
      _close();
      setState(() {
        failure = recording
            ? strings.recordingInterrupted
            : strings.setupInterrupted;
        phase = _Phase.done;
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
    final ready = phase == _Phase.ready;
    final showPreview = ready || phase == _Phase.starting || recording;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.voice
              ? context.strings.voiceMessage
              : context.strings.videoMessage,
        ),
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
                      : showPreview
                      ? _Circle(
                          progress: elapsed / limit,
                          child: widget.recorder.preview(),
                        )
                      : const CircularProgressIndicator(),
                ),
              ),
            ),
            if (!widget.voice && (showPreview || draft != null))
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  context.strings.theEntireFrameWillBeSentIncludingThe,
                  textAlign: TextAlign.center,
                ),
              ),
            if (showPreview)
              Text(
                '${recording ? '●  ' : ''}${_clock(elapsed)} / ${_clock(limit)}',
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
                    child: Text(context.strings.cancel),
                  ),
                  if (failure != null && !widget.voice)
                    FilledButton(
                      onPressed: _reopen,
                      child: Text(context.strings.labelRetry),
                    ),
                  if (ready)
                    FilledButton.icon(
                      onPressed: _start,
                      icon: const Icon(Icons.fiber_manual_record),
                      label: Text(context.strings.startRecording),
                    ),
                  if (phase == _Phase.starting)
                    const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  if (recording)
                    IconButton.filled(
                      tooltip: context.strings.stopRecording,
                      iconSize: 36,
                      onPressed: _finish,
                      icon: const Icon(Icons.stop_rounded),
                    ),
                  if (draft != null && !stopping)
                    FilledButton.icon(
                      onPressed: () => Navigator.pop(context, draft),
                      icon: const Icon(Icons.send),
                      label: Text(context.strings.send),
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
                  ? strings.labelRetry
                  : playing
                  ? strings.pause
                  : strings.playAudio,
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
              child: ActivityBar(
                active: playing,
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
        message: playing ? strings.pause : strings.playVideoMessage,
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
                              ? strings.labelRetry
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
