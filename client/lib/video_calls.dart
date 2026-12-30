import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:uuid/uuid.dart';

import 'localization.dart';
import 'chat.dart';
import 'diagnostics.dart';
import 'client_platform.dart';
import 'room_transport.dart';
import 'android_calls.dart';

part 'group_video.dart';
part 'call_camera.dart';

final videoProvider = Provider<VideoController>((ref) {
  final transport = ref.watch(directTransportProvider);
  final controller = VideoController(
    transport is VideoWire ? transport as VideoWire : null,
  );
  if (isAndroidDevice) {
    final actions = AndroidCallActions(controller.openIncoming)..start();
    ref.onDispose(actions.dispose);
  }
  ref.onDispose(controller.dispose);
  return controller;
});

enum VideoPhase { incoming, outgoing, connecting, connected }

class VideoSession {
  VideoSession(
    this.id,
    this.peer,
    this.outgoing, {
    this.voice = false,
    this.groupTitle,
    this.groupId,
  }) : speaker = !voice,
       phase = outgoing ? VideoPhase.outgoing : VideoPhase.incoming;
  final String id;
  final int peer;
  final bool outgoing;
  final bool voice;
  final String? groupTitle;
  final String? groupId;
  final participants = <int>{};
  final _peers = <int, _GroupPeer>{};
  RTCVideoRenderer? rendererFor(int number) => _peers[number]?.renderer;
  bool failed(int number) => _peers[number]?.failed ?? false;
  Object? iceServers;
  Future<Object?>? starting;
  bool speaker;
  List<String> cameraIds = const [];
  bool frontCamera = true;
  bool switchingCamera = false;
  MediaStream? _replacement;
  MediaStreamTrack? get _videoTrack =>
      (_replacement ?? capture)?.getVideoTracks().firstOrNull;
  bool get canSwitchCamera =>
      !voice &&
      phase == VideoPhase.connected &&
      cameraIds.length > 1 &&
      _videoTrack != null;
  bool backgroundAudio = false;
  bool get canContinueInBackground =>
      voice && backgroundAudio && phase == VideoPhase.connected;
  Map<String, dynamic> get _videoSize => groupTitle == null
      ? {'width': 640, 'height': 480, 'frameRate': 24}
      : {'width': 320, 'height': 240, 'frameRate': 15};
  Map<String, dynamic> get mediaConstraints => {
    'audio': true,
    'video': voice ? false : {'facingMode': 'user', ..._videoSize},
  };
  VideoPhase phase;
  RTCPeerConnection? connection;
  MediaStream? capture;
  RTCVideoRenderer? local;
  RTCVideoRenderer? remote;
  final candidates = <RTCIceCandidate>[];
  bool remoteDescription = false;
  Future<Object?>? reportConnection;
  Future<void> work = Future.value();
  Timer? deadline;

  Future<void>? _stopping;

  void detach() {
    deadline?.cancel();
    // Permission prompts and pending writes may outlive the call screen.
    if (capture != null) _stopping ??= _stopTracks();
    unawaited(work.then((_) => release()));
  }

  Future<void> _stopTracks() async {
    if (_replacement != null) await _discardCamera(_replacement!);
    for (final track in capture?.getTracks() ?? <MediaStreamTrack>[]) {
      try {
        await track.stop();
      } catch (_) {}
    }
  }

  Future<void> release() async {
    deadline?.cancel();
    await (_stopping ??= _stopTracks());
    await Future.wait(_peers.values.map((peer) => peer.release()));
    _peers.clear();
    try {
      await connection?.close();
    } catch (_) {}
    try {
      await connection?.dispose();
    } catch (_) {}
    try {
      await capture?.dispose();
    } catch (_) {}
    try {
      await local?.dispose();
    } catch (_) {}
    try {
      await remote?.dispose();
    } catch (_) {}
  }
}

class VideoController extends ChangeNotifier {
  VideoController(this._wire) {
    _wire?.onVideo = _event;
  }
  final VideoWire? _wire;
  VideoSession? current;
  String? notice;
  bool _foreground = true;
  Map<String, dynamic>? _pendingRing;
  String? _answerId;
  DateTime? _answerDeadline;
  bool get foreground => _foreground;
  set foreground(bool value) {
    _foreground = value;
    if (value && _pendingRing != null) {
      final pending = _pendingRing!;
      _pendingRing = null;
      _event(pending);
    }
  }

  bool _checking = false;
  Future<void> checkIncoming() async {
    if (_checking || !foreground || current != null || _wire == null) return;
    _checking = true;
    try {
      await _wire.video('VideoReady', const []);
    } catch (_) {
      // On a cold start the authenticated listener will connect shortly.
    } finally {
      _checking = false;
    }
  }

  void openIncoming(String id, bool answer) {
    if (!answer) return;
    _answerId = id;
    _answerDeadline = DateTime.now().add(const Duration(seconds: 45));
    final call = current;
    if (call?.id == id && call?.phase == VideoPhase.incoming) {
      _answerId = null;
      unawaited(accept());
    }
  }

  void _begin(VideoSession call, {int? expiresAt}) {
    current = call;
    notice = null;
    final remaining = expiresAt == null
        ? 45000
        : (expiresAt - DateTime.now().millisecondsSinceEpoch).clamp(0, 45000);
    _limit(call, Duration(milliseconds: remaining), strings.noAnswerDetail);
    notifyListeners();
  }

  void _limit(VideoSession call, Duration duration, String message) {
    call.deadline?.cancel();
    call.deadline = Timer(duration, () {
      if (current == call) unawaited(_finish(call, message, signal: true));
    });
  }

  Future<void> dial(int peer, {bool voice = false}) async {
    if (_wire == null || current != null) return;
    final call = VideoSession(const Uuid().v4(), peer, true, voice: voice);
    _begin(call);
    try {
      await _wire.video('VideoStart', [call.id, peer, voice]);
    } catch (_) {
      await _finish(call, strings.contactBusyOrUnavailable, signal: true);
    }
  }

  Future<void> dialGroup(String group, String title, int owner) async {
    if (_wire == null || current != null) return;
    final call = VideoSession(
      const Uuid().v4(),
      owner,
      true,
      groupTitle: title,
      groupId: group,
    );
    _begin(call);
    try {
      await (call.starting = _wire.video('GroupVideoStart', [call.id, group]));
    } on GroupVideoTooLarge {
      await _finish(call, strings.videoCallsAreAvailableInGroupsOfUp);
    } catch (_) {
      await _finish(call, strings.membersAreBusyOrTheGroupIsUnavailable);
    }
  }

  Future<void> accept() async {
    final call = current;
    if (call == null || call.phase != VideoPhase.incoming) return;
    _connecting(call);
    call.work = _accept(call);
    await call.work;
  }

  Future<void> _accept(VideoSession call) async {
    try {
      await _wire!.video('VideoAccept', [call.id, call.voice]);
    } catch (_) {
      await _finish(call, strings.thisCallIsNoLongerAvailable);
    }
  }

  void _connecting(VideoSession call) {
    call.phase = VideoPhase.connecting;
    _limit(call, const Duration(seconds: 60), strings.couldNotConnect);
    notifyListeners();
  }

  Future<void> hangUp() async {
    final call = current;
    if (call == null) return;
    await _finish(
      call,
      null,
      signal: true,
      decline: call.phase == VideoPhase.incoming,
    );
  }

  Future<void> _finish(
    VideoSession call,
    String? message, {
    bool signal = false,
    bool decline = false,
  }) async {
    if (current != call) return;
    current = null;
    call.deadline?.cancel();
    if (call.voice && call.capture != null && !kIsWeb) {
      unawaited(setVoiceService(false));
    }
    notice = message;
    // Detach immediately, including while the Android permission dialog is open.
    call.detach();
    notifyListeners();
    if (signal) {
      try {
        // A quick cancel can race the server transaction that creates invitations.
        await call.starting;
        await call.reportConnection;
        await _wire!.video(decline ? 'VideoDecline' : 'VideoEnd', [call.id]);
      } catch (_) {}
    }
  }

  Future<void> _send(VideoSession call, String kind, String data) async {
    if (current == call) {
      await _wire!.video('VideoSignal', [call.id, kind, data]);
    }
  }

  void _event(Map<String, dynamic> event) {
    final call = current;
    final kind = event['kind'];
    if (kind == 'offline') {
      _pendingRing = null;
      if (call != null) {
        unawaited(
          _finish(
            call,
            strings.connectionLost,
            signal:
                call.groupTitle != null && call.phase != VideoPhase.incoming,
          ),
        );
      }
      return;
    }
    final id = event['id'];
    if (id is! String) return;
    if (kind == 'ended' || kind == 'timeout' || kind == 'answeredElsewhere') {
      if (_pendingRing?['id'] == id) _pendingRing = null;
      if (_answerId == id) _answerId = null;
    }
    if (kind == 'answeredElsewhere') {
      if (call != null && call.id == id) unawaited(_finish(call, null));
      return;
    }
    if (kind == 'ring') {
      final expiry = event['expiresAt'];
      if (expiry is int && expiry <= DateTime.now().millisecondsSinceEpoch) {
        return;
      }
      if (call == null && !foreground) {
        _pendingRing = Map<String, dynamic>.from(event);
        return;
      }
      if (call == null && foreground && event['peer'] is int) {
        _begin(
          VideoSession(
            id,
            event['peer'] as int,
            false,
            voice: event['voice'] == true,
            groupTitle: event['groupTitle'] as String?,
            groupId: event['groupId'] as String?,
          ),
          expiresAt: expiry is int ? expiry : null,
        );
        if (_answerId == id &&
            (_answerDeadline?.isAfter(DateTime.now()) ?? false)) {
          _answerId = null;
          unawaited(accept());
        }
      } else if (id != call?.id) {
        unawaited(_decline(id));
      }
      return;
    }
    if (call == null || call.id != id) return;
    if (kind == 'ended' || kind == 'timeout') {
      unawaited(
        _finish(
          call,
          kind == 'timeout' ? strings.noAnswerDetail : strings.callEnded,
        ),
      );
      return;
    }
    call.work = call.work
        .then((_) async {
          if (current != call) return;
          if (call.groupTitle != null) {
            await _processGroup(call, event);
          } else {
            await _process(call, kind, event['data']);
          }
        })
        .catchError((Object error) {
          unawaited(
            _finish(
              call,
              call.voice
                  ? strings.checkYourConnectionAndMicrophonePermissions
                  : strings.videoCallingUnavailableCheckYourConnectionAndCamera,
              signal: true,
            ),
          );
        });
  }

  void _changed(VideoSession call) {
    if (current == call) notifyListeners();
  }

  Future<void> _decline(String id) async {
    try {
      await _wire!.video('VideoDecline', [id]);
    } catch (_) {}
  }

  Future<void> _process(VideoSession call, dynamic kind, dynamic data) async {
    if (kind == 'accepted' && call.phase == VideoPhase.outgoing) {
      _connecting(call);
      final pc = await _open(call);
      if (current != call) return;
      // Suppress the native plugin's default video receiver in audio-only calls.
      final offer = await (call.voice
          ? pc.createOffer(const {})
          : pc.createOffer());
      await pc.setLocalDescription(offer);
      await _send(call, 'offer', offer.sdp!);
    } else if (kind == 'offer' &&
        !call.outgoing &&
        call.phase == VideoPhase.connecting &&
        call.connection == null) {
      final pc = await _open(call);
      if (current != call) return;
      await _setRemote(
        call,
        pc,
        RTCSessionDescription(data as String, 'offer'),
      );
      final answer = await (call.voice
          ? pc.createAnswer(const {})
          : pc.createAnswer());
      await pc.setLocalDescription(answer);
      await _send(call, 'answer', answer.sdp!);
    } else if (kind == 'answer' &&
        call.outgoing &&
        call.connection != null &&
        !call.remoteDescription) {
      await _setRemote(
        call,
        call.connection!,
        RTCSessionDescription(data as String, 'answer'),
      );
    } else if (kind == 'ice' &&
        call.phase != VideoPhase.incoming &&
        call.phase != VideoPhase.outgoing) {
      final map = jsonDecode(data as String) as Map;
      final candidate = RTCIceCandidate(
        map['candidate'] as String,
        map['sdpMid'] as String?,
        map['sdpMLineIndex'] as int?,
      );
      if (call.remoteDescription) {
        await call.connection!.addCandidate(candidate);
      } else if (call.candidates.length < 128) {
        call.candidates.add(candidate);
      }
    }
  }

  Future<void> _setRemote(
    VideoSession call,
    RTCPeerConnection pc,
    RTCSessionDescription desc,
  ) async {
    await pc.setRemoteDescription(desc);
    call.remoteDescription = true;
    for (final item in call.candidates) {
      await pc.addCandidate(item);
    }
    call.candidates.clear();
  }

  Future<RTCPeerConnection> _open(VideoSession call) async {
    final ice = await _wire!.video('VideoIce', [call.id]);
    if (current != call) throw StateError('Ended');
    final pc = call.connection = await createPeerConnection({
      'iceServers': ice,
      'sdpSemantics': 'unified-plan',
    });
    if (!call.voice) {
      call.local = RTCVideoRenderer();
      await call.local!.initialize();
    }
    // On web the remote renderer also owns the audio element.
    if (!call.voice || kIsWeb) {
      call.remote = RTCVideoRenderer();
      await call.remote!.initialize();
    }
    if (current != call) throw StateError('Ended');
    pc.onIceCandidate = (candidate) {
      if (candidate.candidate?.isNotEmpty == true) {
        unawaited(
          _send(call, 'ice', jsonEncode(candidate.toMap())).catchError((
            Object _,
          ) {
            if (current == call && call.phase != VideoPhase.connected) {
              unawaited(_finish(call, strings.connectionLost, signal: true));
            }
          }),
        );
      }
    };
    pc.onTrack = (event) {
      if (current == call &&
          event.streams.isNotEmpty &&
          (!call.voice || event.track.kind == 'audio')) {
        call.remote?.srcObject = event.streams.first;
        notifyListeners();
      }
    };
    pc.onConnectionState = (state) {
      if (current != call) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        call.deadline?.cancel();
        call.phase = VideoPhase.connected;
        call.reportConnection ??= _wire
            .video('VideoConnected', [call.id])
            .timeout(const Duration(seconds: 3))
            .catchError((Object _) => null);
        notifyListeners();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        diagnostics.add(Incident.callFailed);
        unawaited(_finish(call, strings.connectionLost, signal: true));
      } else if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _limit(call, const Duration(seconds: 12), strings.connectionLost);
      }
    };
    final media = call.capture = await navigator.mediaDevices.getUserMedia(
      call.mediaConstraints,
    );
    if (current != call) throw StateError('Ended');
    if (media.getAudioTracks().isEmpty ||
        (!call.voice && media.getVideoTracks().isEmpty)) {
      throw StateError('Missing media track');
    }
    for (final track
        in call.voice ? media.getAudioTracks() : media.getTracks()) {
      await pc.addTrack(track, media);
    }
    call.local?.srcObject = media;
    if (!call.voice) unawaited(_detectCameras(call));
    if (!kIsWeb && current == call) {
      if (call.voice) call.backgroundAudio = await setVoiceService(true);
      if (current != call) throw StateError('Ended');
      try {
        await Helper.setSpeakerphoneOn(call.speaker);
      } catch (_) {
        // Continue on the system audio route if switching is unavailable.
      }
    }
    if (current == call) notifyListeners();
    return pc;
  }

  Future<bool> toggleSpeaker() async {
    final call = current;
    if (kIsWeb || call == null || !call.voice || call.capture == null) {
      return false;
    }
    final next = !call.speaker;
    try {
      await Helper.setSpeakerphoneOn(next);
      if (current != call) return false;
      call.speaker = next;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  void toggleMicrophone() {
    final tracks = current?.capture?.getAudioTracks() ?? [];
    for (final track in tracks) {
      track.enabled = !track.enabled;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _wire?.onVideo = null;
    final call = current;
    current = null;
    call?.deadline?.cancel();
    if (call?.voice == true && call?.capture != null && !kIsWeb) {
      unawaited(setVoiceService(false));
    }
    call?.detach();
    super.dispose();
  }
}
