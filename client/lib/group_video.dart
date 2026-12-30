part of 'video_calls.dart';

class _GroupPeer {
  _GroupPeer(this.number, this.offerer);
  final int number;
  final bool offerer;
  RTCPeerConnection? connection;
  RTCVideoRenderer? renderer;
  bool described = false;
  bool failed = false;
  final pending = <RTCIceCandidate>[];

  Future<void> release() async {
    final pc = connection;
    final view = renderer;
    connection = null;
    renderer = null;
    try {
      await pc?.close();
    } catch (_) {}
    try {
      await pc?.dispose();
    } catch (_) {}
    try {
      await view?.dispose();
    } catch (_) {}
  }
}

extension _Conference on VideoController {
  Future<void> _processGroup(
    VideoSession call,
    Map<String, dynamic> event,
  ) async {
    if (event['kind'] == 'groupPeers') {
      final members = (event['peers'] as List).cast<int>().toSet();
      call.participants
        ..clear()
        ..addAll(members);
      for (final n in call._peers.keys.toList()) {
        if (!members.contains(n)) await call._peers.remove(n)!.release();
      }
      if (current != call) return;
      if (members.isEmpty) {
        call.phase = call.outgoing
            ? VideoPhase.outgoing
            : VideoPhase.connecting;
        _changed(call);
        return;
      }
      if (call.phase == VideoPhase.outgoing) _connecting(call);
      if (call.capture == null) await _groupMedia(call);
      if (current != call) return;
      final self = event['number'] as int;
      final added = <_GroupPeer>[];
      for (final n in members) {
        if (call._peers.containsKey(n)) continue;
        final peer = call._peers[n] = _GroupPeer(n, self < n);
        added.add(peer);
      }
      _changed(call);
      await Future.wait(
        added.map((peer) async {
          try {
            await _connectPeer(call, peer);
          } catch (_) {
            _failedPeer(call, peer);
          }
        }),
      );
      return;
    }
    final peer = call._peers[event['peer']];
    if (peer == null || peer.failed) return;
    if (event['kind'] == 'groupFailed') {
      _failedPeer(call, peer);
      return;
    }
    if (event['kind'] != 'groupSignal') return;
    try {
      final pc = peer.connection!;
      final type = event['type'] as String;
      final data = event['data'] as String;
      if (type == 'ice') {
        final map = jsonDecode(data) as Map;
        final ice = RTCIceCandidate(
          map['candidate'] as String,
          map['sdpMid'] as String?,
          map['sdpMLineIndex'] as int?,
        );
        if (peer.described) {
          await pc.addCandidate(ice);
        } else if (peer.pending.length < 128) {
          peer.pending.add(ice);
        }
        return;
      }
      if (peer.described || type != (peer.offerer ? 'answer' : 'offer')) return;
      await pc.setRemoteDescription(RTCSessionDescription(data, type));
      peer.described = true;
      for (final item in peer.pending) {
        await pc.addCandidate(item);
      }
      peer.pending.clear();
      if (!peer.offerer && current == call) {
        final answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);
        await _signalPeer(call, peer, 'answer', answer.sdp!);
      }
    } catch (_) {
      // A broken link must not disconnect the other participants.
      if (event['type'] != 'ice') _failedPeer(call, peer);
    }
  }

  Future<void> _groupMedia(VideoSession call) async {
    call.iceServers = await _wire!.video('VideoIce', [call.id]);
    if (current != call) return;
    call.local = RTCVideoRenderer();
    await call.local!.initialize();
    if (current != call) return;
    final media = call.capture = await navigator.mediaDevices.getUserMedia(
      call.mediaConstraints,
    );
    if (current != call) return;
    if (media.getAudioTracks().isEmpty || media.getVideoTracks().isEmpty) {
      throw StateError('Missing media track');
    }
    call.local!.srcObject = media;
    unawaited(_detectCameras(call));
    if (!kIsWeb) {
      try {
        await Helper.setSpeakerphoneOn(true);
      } catch (_) {}
    }
  }

  void _failedPeer(VideoSession call, _GroupPeer peer) {
    if (current != call || call._peers[peer.number] != peer || peer.failed) {
      return;
    }
    peer.failed = true;
    unawaited(peer.release());
    _changed(call);
  }

  Future<void> _signalPeer(
    VideoSession call,
    _GroupPeer peer,
    String type,
    String data,
  ) async {
    if (current != call || peer.failed || call._peers[peer.number] != peer) {
      return;
    }
    await _wire!
        .video('GroupVideoSignal', [call.id, peer.number, type, data])
        .timeout(const Duration(seconds: 12));
  }

  Future<void> _connectPeer(VideoSession call, _GroupPeer peer) async {
    final media = call.capture!;
    final pc = peer.connection = await createPeerConnection({
      'iceServers': call.iceServers,
      'sdpSemantics': 'unified-plan',
    });
    peer.renderer = RTCVideoRenderer();
    await peer.renderer!.initialize();
    if (current != call) return;
    pc.onIceCandidate = (candidate) {
      if (candidate.candidate?.isNotEmpty == true) {
        unawaited(
          _signalPeer(
            call,
            peer,
            'ice',
            jsonEncode(candidate.toMap()),
          ).catchError((Object _) {}),
        );
      }
    };
    pc.onTrack = (event) {
      if (current != call ||
          peer.failed ||
          call._peers[peer.number] != peer ||
          event.streams.isEmpty) {
        return;
      }
      peer.renderer?.srcObject = event.streams.first;
      _changed(call);
    };
    pc.onConnectionState = (state) {
      if (current != call || peer.failed || call._peers[peer.number] != peer) {
        return;
      }
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        call.deadline?.cancel();
        call.phase = VideoPhase.connected;
        call.reportConnection ??= _wire!
            .video('VideoConnected', [call.id])
            .timeout(const Duration(seconds: 3))
            .catchError((Object _) => null);
        _changed(call);
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _failedPeer(call, peer);
      }
    };
    // Keep both tracks in the same remote stream even after a camera change.
    for (final track in [...media.getAudioTracks(), call._videoTrack!]) {
      await pc.addTrack(track, media);
    }
    if (peer.offerer && current == call) {
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      await _signalPeer(call, peer, 'offer', offer.sdp!);
    }
  }
}
