part of 'photo_transfer.dart';

const _plainChunk = _chunk - 40;
final _historyItem = RegExp(
  r'^(image|video|voice|link|file)-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
);

extension DeviceHistory on PhotoSync {
  void _watchHistory(FirebaseDirect api) {
    _history = api.database
        .collection('subscribers/$owner/deviceSync')
        .snapshots(includeMetadataChanges: true)
        .where((s) => !s.metadata.isFromCache)
        .listen(
          (snapshot) {
            _jobs.clear();
            for (final doc in snapshot.docs) {
              final job = doc.data();
              if ((job['source'] == api.deviceId && job['item'] == null) ||
                  (job['target'] == api.deviceId && job['item'] != null)) {
                _jobs[doc.id] = job;
              }
            }
            unawaited(_drainHistory(api));
          },
          onError: (Object _) {
            _historyRetry?.cancel();
            if (!_closed) {
              _historyRetry = Timer(
                const Duration(seconds: 30),
                () => _watchHistory(api),
              );
            }
          },
          cancelOnError: true,
        );
  }

  Future<void> _drainHistory(FirebaseDirect api) async {
    if (_syncing || _closed) return;
    _syncing = true;
    try {
      while (!_closed && _jobs.isNotEmpty) {
        final id = _jobs.keys.first;
        final job = _jobs[id]!;
        if ((job['expiresAt'] as Timestamp).toDate().isBefore(DateTime.now())) {
          _jobs.remove(id);
          continue;
        }
        try {
          await historyStep(
            id,
            api.deviceId,
            job,
            () => accountSeed(api.credential),
          );
          if (identical(_jobs[id], job)) _jobs.remove(id);
        } catch (_) {
          if (!identical(_jobs[id], job)) continue;
          _historyRetry?.cancel();
          if (!_closed) {
            _historyRetry = Timer(
              const Duration(seconds: 20),
              () => _drainHistory(api),
            );
          }
          break;
        }
      }
    } finally {
      _syncing = false;
    }
  }

  Future<void> historyStep(
    String pair,
    String device,
    Map<String, dynamic> job,
    Future<Uint8List> Function() loadSeed,
  ) async {
    final path = 'sync/$pair';
    final send = job['source'] == device;
    if (send
        ? job['item'] != null
        : job['target'] != device || job['item'] == null) {
      return;
    }
    final seed = await loadSeed();
    final cipher.SecretKey secret;
    try {
      secret = await cipher.Hkdf(hmac: cipher.Hmac.sha256(), outputLength: 32)
          .deriveKey(
            secretKey: cipher.SecretKey(seed),
            nonce: utf8.encode('KitchenTable/device-sync/v1'),
            info: utf8.encode(pair),
          );
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
    final box = cipher.Xchacha20.poly1305Aead();
    List<int> aad(String key, int size, int offset) =>
        utf8.encode('$pair/$key/$size/$offset');
    if (send) {
      final keys = await disk.keys()
        ..sort();
      final pending = keys.where((k) => k.startsWith('out-$owner-')).toSet();
      for (final key in keys) {
        if (!_historyItem.hasMatch(key) ||
            key.compareTo(job['cursor'] as String) <= 0) {
          continue;
        }
        final id = key.substring(key.indexOf('-') + 1);
        if (_revoked.contains(id) ||
            pending.contains('out-$owner-$id') ||
            keys.contains('queue-$owner-$id')) {
          continue;
        }
        final bytes = await disk.read(key);
        if (bytes == null || bytes.isEmpty) continue;
        final size =
            bytes.length +
            40 * ((bytes.length + _plainChunk - 1) ~/ _plainChunk);
        final upload = const Uuid().v4();
        for (
          int i = 0, offset = 0;
          i < bytes.length;
          i += _plainChunk, offset += _chunk
        ) {
          if (_revoked.contains(id)) {
            throw StateError('Revoked during transfer');
          }
          final encrypted = await box.encrypt(
            Uint8List.sublistView(bytes, i, min(i + _plainChunk, bytes.length)),
            secretKey: secret,
            aad: aad(key, size, offset),
          );
          await _request('PUT', path, {
            'key': key,
            'size': '$size',
            'offset': '$offset',
            'upload': upload,
          }, bytes: encrypted.concatenation());
        }
        return;
      }
      await _request('POST', '$path/complete', {});
      return;
    }
    final key = job['item'] as String;
    final size = job['size'] as int;
    if (!_historyItem.hasMatch(key) ||
        size <= 40 ||
        size > 20 * 1024 * 1024 + 2048) {
      throw const FormatException();
    }
    final id = key.substring(key.indexOf('-') + 1);
    if (!_revoked.contains(id)) {
      final bytes = BytesBuilder(copy: false);
      for (int offset = 0; offset < size; offset += _chunk) {
        final chunk = (await _request('GET', path, {
          'key': key,
          'offset': '$offset',
        })).bodyBytes;
        if (chunk.length != min(_chunk, size - offset)) {
          throw const FormatException();
        }
        bytes.add(
          await box.decrypt(
            cipher.SecretBox.fromConcatenation(
              chunk,
              nonceLength: 24,
              macLength: 16,
            ),
            secretKey: secret,
            aad: aad(key, size, offset),
          ),
        );
      }
      if (!_closed && !_revoked.contains(id)) {
        final data = bytes.takeBytes();
        await disk.write(key, data);
        if (!listEquals(await disk.read(key), data)) {
          throw StateError('Storage verification failed');
        }
        if (_revoked.contains(id)) {
          await disk.remove(key);
        } else if (!_closed) {
          stored(id);
        }
      }
    }
    await _request('POST', '$path/saved', {'key': key});
  }
}
