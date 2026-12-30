part of 'video_calls.dart';

Future<void> _discardCamera(MediaStream stream) async {
  for (final track in stream.getVideoTracks()) {
    try {
      await track.stop();
    } catch (_) {}
  }
  try {
    await stream.dispose();
  } catch (_) {}
}

extension CallCamera on VideoController {
  Future<void> _detectCameras(VideoSession call) async {
    try {
      // Device identifiers become available only after camera permission.
      final cameras = await Helper.cameras;
      if (current != call) return;
      call.cameraIds = cameras.map((c) => c.deviceId).toSet().toList();
      call.frontCamera =
          call._videoTrack?.getSettings()['facingMode'] != 'environment';
      _changed(call);
    } catch (_) {
      // Device enumeration must never prevent a call.
    }
  }

  Future<bool> switchCamera() async {
    final call = current;
    if (call == null || !call.canSwitchCamera || call.switchingCamera) {
      return false;
    }
    call.switchingCamera = true;
    var changed = false;
    // Serialize with the roster so a participant cannot join halfway through.
    call.work = call.work.then((_) async {
      if (current != call) return;
      try {
        final track = call._videoTrack!;
        if (isAndroidDevice) {
          // Android changes the capturer in place and returns isFrontCamera.
          call.frontCamera = await Helper.switchCamera(track);
        } else {
          await _replaceCamera(call, track);
        }
        changed = current == call;
      } catch (_) {
        // A busy or unavailable camera must not terminate the conversation.
      } finally {
        call.switchingCamera = false;
        _changed(call);
      }
    });
    _changed(call);
    await call.work;
    return changed;
  }

  Future<void> _replaceCamera(VideoSession call, MediaStreamTrack old) async {
    final settings = old.getSettings();
    final ids = call.cameraIds;
    final index = ids.indexOf(settings['deviceId'] ?? ids.first);
    final nextId = ids[(index + 1) % ids.length];
    // A mobile browser may expose USB cameras without a facing direction.
    final byLens =
        kIsWeb &&
        (settings['facingMode'] == 'user' ||
            settings['facingMode'] == 'environment');
    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': false,
      'video': {
        ...call._videoSize,
        if (byLens)
          'facingMode': {'exact': call.frontCamera ? 'environment' : 'user'}
        else if (kIsWeb)
          'deviceId': {'exact': nextId}
        else
          'optional': [
            {'sourceId': nextId},
          ],
      },
    });
    final updated = <RTCRtpSender>[];
    final previous = call._replacement;
    try {
      final video = stream.getVideoTracks().single;
      final actual = video.getSettings();
      if (actual['deviceId'] != null &&
          actual['deviceId'] != '' &&
          actual['deviceId'] == settings['deviceId']) {
        throw StateError('Camera unchanged');
      }
      final connections = [
        ?call.connection,
        for (final peer in call._peers.values)
          if (!peer.failed) ?peer.connection,
      ];
      for (final pc in connections) {
        if (current != call) throw StateError('Ended');
        final sender = (await pc.getSenders()).firstWhere(
          (s) => s.track?.kind == 'video',
        );
        await sender.replaceTrack(video);
        updated.add(sender);
      }
      if (current != call) throw StateError('Ended');
      call.local!.srcObject = stream;
      call._replacement = stream;
      call.frontCamera = actual['facingMode'] == null
          ? (byLens ? !call.frontCamera : nextId == ids.first)
          : actual['facingMode'] == 'user';
    } catch (_) {
      for (final sender in updated) {
        try {
          if (current == call) await sender.replaceTrack(old);
        } catch (_) {}
      }
      await _discardCamera(stream);
      rethrow;
    }
    // The initial stream also owns the live microphone.
    if (previous != null) {
      await _discardCamera(previous);
    } else {
      try {
        await old.stop();
      } catch (_) {}
    }
  }
}
