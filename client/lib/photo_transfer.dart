import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as cipher;
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'localization.dart';
import 'diagnostics.dart';
import 'chat.dart';
import 'chat_file.dart';
import 'outbox.dart';
import 'offline.dart';
import 'saved_covers.dart';
import 'groups.dart';
import 'firebase_transport.dart';
import 'links.dart';
import 'link_service.dart';
import 'messaging_keys.dart';
import 'photo_storage.dart';
import 'photo_validation.dart';
import 'room_transport.dart';
import 'voice_audio.dart';

part 'device_history.dart';

String mediaKey(
  String id, {
  int? roundSeconds,
  int? voiceSeconds,
  String? fileName,
}) => fileName != null
    ? 'file-$id'
    : voiceSeconds != null
    ? 'voice-$id'
    : roundSeconds != null
    ? 'video-$id'
    : 'image-$id';

const _chunk = 512 * 1024;
String get documentQuotaError => strings.fileLimitOf200MbReached;
final photoStorageProvider = Provider((ref) => PhotoStorage());
final photoSyncProvider = Provider<PhotoSync?>((ref) {
  final api = ref.watch(directTransportProvider);
  final owner = ref.watch(directChatProvider.select((s) => s.number));
  final online = ref.watch(
    directChatProvider.select((s) => s.connection == Connection.online),
  );
  if (api is! FirebaseDirect || owner == null) return null;
  final cache = ref.watch(offlineProvider);
  final sync = PhotoSync(
    api.apiHeaders,
    () => api.database
        .collection('subscribers/$owner/photoInbox')
        .snapshots(includeMetadataChanges: true)
        .where((snapshot) => !snapshot.metadata.isFromCache)
        .map(
          (snap) => {
            for (final doc in snap.docs)
              if ((doc.data()['devices'] as List?)?.contains(api.deviceId) ??
                  true)
                doc.id: doc.data(),
          },
        ),
    owner,
    ref.watch(photoStorageProvider),
    (id) {
      if (!ref.mounted) return;
      ref.invalidate(photoBytesProvider(id));
      ref.invalidate(videoBytesProvider(id));
      ref.invalidate(voiceBytesProvider(id));
      ref.invalidate(documentAvailableProvider(id));
      ref.invalidate(linkContentProvider(id));
      ref.invalidate(savedCoverArrivalProvider(id));
      ref.invalidate(savedPhotosProvider);
    },
    queue: (id, job) async {
      final group = job['group'] as String?;
      final session = group == null
          ? null
          : ref
                .read(groupEntriesProvider)
                .value
                ?.where((e) => e.id == group)
                .firstOrNull
                ?.session;
      if (group != null && session == null) {
        throw FormatException(strings.groupUnavailable);
      }
      await ref
          .read(outboxProvider(owner).notifier)
          .enqueue(
            peer: job['peer'] as int?,
            session: session,
            mediaId: id,
            media: job,
          );
    },
    covers: cache == null
        ? null
        : SavedCovers(cache, () => api.encryption.messages),
    decodeLink: ref.watch(linkServiceProvider)?.receive,
  );
  ref.onDispose(sync.dispose);
  if (!online) return sync;
  ref.listen(
    directChatProvider.select((s) => s.removals.photos),
    (_, photos) => sync.revoke(photos),
    fireImmediately: true,
  );
  sync.start();
  sync._watchHistory(api);
  return sync;
});

final savedPhotosProvider = FutureProvider.autoDispose<List<String>>((
  ref,
) async {
  final keys = await ref.watch(photoStorageProvider).keys();
  return keys
      .where((key) => key.startsWith('image-'))
      .map((key) => key.substring(6))
      .toList();
});

final linkContentProvider = FutureProvider.autoDispose
    .family<LinkContent?, String>((ref, id) async {
      final bytes = await ref.watch(photoStorageProvider).read('link-$id');
      return bytes == null ? null : LinkContent.decode(bytes);
    });

// Don't load every document in the visible chat into memory.
final documentAvailableProvider = FutureProvider.autoDispose
    .family<bool, String>(
      (ref, id) async =>
          (await ref.watch(photoStorageProvider).keys()).contains('file-$id'),
    );

final photoBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>(
      (ref, id) async => ref.watch(photoStorageProvider).read('image-$id'),
    );

final voiceBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>(
      (ref, id) => ref.watch(photoStorageProvider).read('voice-$id'),
    );

final videoBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, id) async {
      final storage = ref.watch(photoStorageProvider);
      // Older clients acknowledged the same transfer using the image prefix.
      return await storage.read('video-$id') ?? await storage.read('image-$id');
    });

final photoReceiptProvider = StreamProvider.autoDispose
    .family<({int saved, int total}), String>((ref, id) {
      final api = ref.watch(directTransportProvider);
      if (api is! FirebaseDirect ||
          ref.watch(directChatProvider.select((s) => s.connection)) !=
              Connection.online) {
        return const Stream.empty();
      }
      return api.database
          .doc('photoTransfers/$id')
          .snapshots()
          .where((s) => s.exists)
          .map(
            (s) => (
              saved: s.get('delivered') as int,
              total: s.get('total') as int,
            ),
          );
    });

class PhotoSync extends ChangeNotifier {
  PhotoSync(
    this.headers,
    this.inbox,
    this.owner,
    this.disk,
    this.stored, {
    http.Client? client,
    this.decodeLink,
    this.covers,
    this.queue,
  }) : _client = client ?? http.Client();
  final Future<Map<String, String>> Function() headers;
  final Stream<Map<String, Map<String, dynamic>>> Function() inbox;
  final void Function(String) stored;
  final int owner;
  final PhotoStorage disk;
  final Future<LinkContent> Function(String, Uint8List, Map<String, dynamic>)?
  decodeLink;
  final Future<void> Function(String, Map<String, dynamic>)? queue;
  final http.Client _client;
  final SavedCovers? covers;
  final _noteCards = <String, ({SavedCardKey key, String text})>{};
  final _inbox = <String, Map<String, dynamic>>{};
  bool _hasInbox = false;
  final progress = <String, double>{};
  final errors = <String, String>{};
  StreamSubscription<Object?>? _subscription;
  StreamSubscription<Object?>? _history;
  Timer? _historyRetry;
  bool _syncing = false;
  final _jobs = <String, Map<String, dynamic>>{};
  Timer? _retry;
  bool _closed = false, _busy = false, _again = false;
  void _update() {
    if (!_closed) notifyListeners();
  }

  final _revoked = <String>{};
  final _cleanup = <String>{};
  void revoke(Set<String> ids) {
    _cleanup.addAll(ids.difference(_revoked));
    _revoked.addAll(ids);
    if (_cleanup.isNotEmpty) unawaited(run());
  }

  Future<void> _purge(String id) async {
    await disk.remove('out-$owner-$id');
    await disk.remove('part-$id');
    await disk.remove('image-$id');
    await disk.remove('video-$id');
    await disk.remove('voice-$id');
    await disk.remove('file-$id');
    await _removeChunks(id);
    await disk.remove('link-$id');
    await disk.remove('seen-$owner-$id');
    if (!_closed) stored(id);
    _cleanup.remove(id);
  }

  Future<void> _removeChunks(String id) async {
    for (final key in await disk.keys()) {
      if (key.startsWith('chunk-$id-')) await disk.remove(key);
    }
  }

  void start() {
    _watchInbox();
    unawaited(run());
  }

  Timer? _reconnect;
  void _watchInbox() {
    _subscription = inbox().listen(
      (entries) {
        _hasInbox = true;
        _inbox
          ..clear()
          ..addAll(entries);
        unawaited(run());
      },
      onError: (Object _) {
        if (!_closed) {
          _reconnect?.cancel();
          _reconnect = Timer(const Duration(seconds: 30), _watchInbox);
        }
      },
      cancelOnError: true,
    );
  }

  Future<String> enqueue(
    Uint8List bytes, {
    int? peer,
    String? group,
    int? roundSeconds,
    int? voiceSeconds,
    String? fileName,
  }) async {
    if (fileName != null) {
      ChatFile(fileName, bytes.length);
      if (voiceSeconds != null || roundSeconds != null) {
        throw FormatException(strings.chooseOneAttachmentType);
      }
    }
    if (voiceSeconds != null &&
        (roundSeconds != null || voiceDuration(bytes) != voiceSeconds)) {
      throw FormatException(strings.couldNotVerifyTheVoiceMessage);
    }
    if (roundSeconds != null &&
        (roundSeconds < 1 || roundSeconds > maxRoundSeconds)) {
      throw FormatException(strings.videoMessageLimit(maxRoundSeconds));
    }
    if (fileName == null && (bytes.isEmpty || bytes.length > maxPhotoSize)) {
      throw FormatException(strings.attachAFileUpTo10Mb);
    }
    final id = const Uuid().v4();
    final key = mediaKey(
      id,
      roundSeconds: roundSeconds,
      voiceSeconds: voiceSeconds,
      fileName: fileName,
    );
    await disk.write(key, bytes);
    final job = <String, dynamic>{
      'size': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'peer': ?peer,
      'group': ?group,
      'roundSeconds': ?roundSeconds,
      'voiceSeconds': ?voiceSeconds,
      'fileName': ?fileName,
    };
    try {
      if (queue != null) {
        await queue!(id, job);
        return id;
      }
      await disk.write(
        'out-$owner-$id',
        Uint8List.fromList(utf8.encode(jsonEncode(job))),
      );
    } catch (_) {
      await disk.remove(key);
      rethrow;
    }
    unawaited(run());
    return id;
  }

  Future<http.Response> _request(
    String method,
    String path,
    Map<String, String> query, {
    Uint8List? bytes,
  }) async {
    if (_closed) throw StateError('Disconnected');
    final req = http.Request(
      method,
      Uri.parse('$chatServer/photos/$path').replace(queryParameters: query),
    )..headers.addAll(await headers());
    if (bytes != null) {
      req.headers['Content-Type'] = 'application/octet-stream';
      req.bodyBytes = bytes;
    }
    final response = await _client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 35));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PhotoRequestError(response.statusCode);
    }
    return response;
  }

  Future<void> _send(String id, String key) async {
    final raw = await disk.read(key);
    if (raw == null) return;
    final job = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    await _upload(id, job);
    await disk.remove(key);
  }

  Future<void> publishQueued(String id, Map<String, dynamic> job) async {
    try {
      progress[id] = 0;
      _update();
      await _upload(id, job);
    } finally {
      progress.remove(id);
      _update();
    }
  }

  Future<void> _upload(String id, Map<String, dynamic> job) async {
    final bytes = await disk.read(
      mediaKey(
        id,
        roundSeconds: job['roundSeconds'] as int?,
        voiceSeconds: job['voiceSeconds'] as int?,
        fileName: job['fileName'] as String?,
      ),
    );
    if (bytes == null) {
      throw FormatException(strings.localCopyUnavailable);
    }
    final fileName = job['fileName'] as String?;
    final params = {
      if (job['peer'] == owner) 'saved': 'true',
      if (fileName != null) 'file': 'true',
      for (final k in ['peer', 'group', 'size'])
        if (job[k] != null) k: '${job[k]}',
    };
    var offset = 0;
    while (offset < bytes.length) {
      final response = await _request(
        'PUT',
        id,
        {...params, 'offset': '$offset'},
        bytes: Uint8List.sublistView(
          bytes,
          offset,
          min(bytes.length, offset + _chunk),
        ),
      );
      final next = jsonDecode(response.body)['offset'] as int;
      if (next <= offset || next > bytes.length) {
        throw const FormatException('Invalid offset');
      }
      offset = next;
      progress[id] = offset / bytes.length;
      _update();
    }
    await _request('POST', '$id/publish', {
      ...params,
      'sha256': job['sha256'] as String,
      if (job['roundSeconds'] != null) 'roundSeconds': '${job['roundSeconds']}',
      if (job['voiceSeconds'] != null) 'voiceSeconds': '${job['voiceSeconds']}',
    }, bytes: fileName == null ? null : utf8.encode(fileName));
  }

  Future<void> markLinkRead(String id) async {
    if (_closed ||
        _revoked.contains(id) ||
        await disk.read('link-$id') == null) {
      return;
    }
    await disk.write('seen-$owner-$id', Uint8List.fromList([1]));
    await run();
  }

  // Only offer notes confirmed by Firestore. This also migrates the chosen
  // covers from installations that stored them locally before sync existed.
  Future<void> offerSavedCards(List<Json> rows) async {
    if (_closed || covers == null) return;
    for (final row in rows) {
      final text = row['text'];
      if (text is! String || linksIn(text, saved: true).isEmpty) continue;
      final SavedCardKey key = (
        owner: owner,
        id: row['id'],
        revision: row['revision'] ?? 0,
      );
      _noteCards[savedCoverId(key)] = (key: key, text: text);
    }
    if (_noteCards.isNotEmpty) await run();
  }

  Future<void> _sendCover(String id, SavedCardKey key, String text) async {
    final service = covers!;
    final card = await service.cache.readNoteCard(owner, key.id);
    if (card == null ||
        card['revision'] != key.revision ||
        card['text'] != text) {
      return;
    }
    final content = LinkContent.fromPreview(text, card, saved: true);
    if (!content.preview || content.image == null) return;
    // Keep an identical packet across restarts if the HTTP response was lost.
    final pending = 'pending-cover-$id';
    var bytes = await disk.read(pending);
    if (bytes == null) {
      bytes = await service.seal(key, content);
      await disk.write(pending, bytes);
    }
    try {
      await _request('POST', '$id/cover', {
        'note': key.id,
        'revision': key.revision.toString(),
      }, bytes: bytes);
      await disk.write('link-$id', bytes);
    } on PhotoRequestError catch (error) {
      if (error.status != 409) rethrow;
      // The note was removed, superseded or already covered by another device.
    }
    await disk.remove(pending);
  }

  Future<void> _receiveLink(String id, Map<String, dynamic> meta) async {
    final key = 'link-$id';
    final marker = 'seen-$owner-$id';
    if (await disk.read(key) == null) {
      final response = await _request('GET', id, {
        'offset': '0',
        'link': 'true',
      });
      final bytes = response.bodyBytes;
      if (bytes.length != meta['size'] ||
          bytes.length > maxLinkPacketSize ||
          sha256.convert(bytes).toString() != meta['sha256']) {
        throw FormatException(strings.linkVerificationFailed);
      }
      final note = meta['savedNote'];
      if (note != null) {
        final SavedCardKey card = (
          owner: owner,
          id: note,
          revision: meta['revision'],
        );
        if (meta['sender'] != owner ||
            meta['peer'] != owner ||
            meta['group'] != '' ||
            savedCoverId(card) != id ||
            covers == null) {
          throw FormatException(strings.linkVerificationFailed);
        }
        await covers!.restore(card, bytes);
        if (_closed || _revoked.contains(id)) return;
        // QR history can copy this packet without exposing the private note.
        await disk.write(key, bytes);
      } else {
        final content = await decodeLink!(id, bytes, meta);
        if (_closed || _revoked.contains(id)) return;
        await disk.write(key, content.encode());
      }
      if (!_closed) stored(id);
    }
    if ((meta['sender'] == owner || await disk.read(marker) != null) &&
        !_revoked.contains(id)) {
      await _request('POST', '$id/read', {});
      await disk.remove(marker);
      _inbox.remove(id);
    }
  }

  // Persist only the new chunk on each step. Rewriting the prefix for a
  // 20 MiB file would write 410 MiB before the final save.
  Future<void> _receiveDocument(String id, Map<String, dynamic> meta) async {
    final file = ChatFile(meta['fileName'] as String, meta['size'] as int);
    final key = 'file-$id';
    final previous = await disk.read(key);
    if (previous == null ||
        previous.length != file.size ||
        sha256.convert(previous).toString() != meta['sha256']) {
      final result = Uint8List(file.size);
      var offset = 0;
      while (offset < file.size) {
        if (_closed || _revoked.contains(id)) return;
        final chunkKey = 'chunk-$id-$offset';
        final cached = await disk.read(chunkKey);
        final data =
            cached ??
            (await _request('GET', id, {
              'offset': '$offset',
              'file': 'true',
            })).bodyBytes;
        if (_closed || _revoked.contains(id)) return;
        if (data.isEmpty || data.length > min(_chunk, file.size - offset)) {
          await _removeChunks(id);
          throw FormatException(strings.invalidFilePart);
        }
        if (cached == null) await disk.write(chunkKey, data);
        result.setRange(offset, offset + data.length, data);
        offset += data.length;
        progress[id] = offset / file.size;
        _update();
      }
      if (sha256.convert(result).toString() != meta['sha256']) {
        await _removeChunks(id);
        throw FormatException(strings.fileVerificationFailed);
      }
      await disk.write(key, result);
      if (!_closed) stored(id);
    }
    await _removeChunks(id);
    if (_closed || _revoked.contains(id)) return;
    await _request('POST', '$id/saved', {});
    _inbox.remove(id);
  }

  Future<void> _receive(String id, Map<String, dynamic> meta) async {
    if (meta['fileName'] != null) return _receiveDocument(id, meta);
    if (meta['link'] == true) return _receiveLink(id, meta);
    final size = meta['size'] as int;
    if (size <= 0 || size > maxPhotoSize) {
      throw const FormatException('Invalid size');
    }
    final voice = meta['voiceSeconds'] as int?;
    final key = mediaKey(
      id,
      roundSeconds: meta['roundSeconds'] as int?,
      voiceSeconds: voice,
    );
    final previous = await disk.read(key);
    if (previous == null ||
        previous.length != size ||
        sha256.convert(previous).toString() != meta['sha256']) {
      final partial = await disk.read('part-$id');
      final bytes = BytesBuilder(copy: false);
      if (partial != null && partial.length <= size) bytes.add(partial);
      while (bytes.length < size) {
        final next = await _request('GET', id, {
          'offset': '${bytes.length}',
          if (voice != null) 'voice': 'true',
        });
        if (_revoked.contains(id) || _closed) return;
        if (next.bodyBytes.isEmpty ||
            next.bodyBytes.length > size - bytes.length) {
          throw const FormatException('Invalid part');
        }
        bytes.add(next.bodyBytes);
        await disk.write('part-$id', bytes.toBytes());
        progress[id] = bytes.length / size;
        _update();
      }
      final complete = bytes.takeBytes();
      if (sha256.convert(complete).toString() != meta['sha256']) {
        await disk.remove('part-$id');
        throw FormatException(strings.fileVerificationFailed);
      }
      if (voice != null && voiceDuration(complete) != voice) {
        throw FormatException(strings.couldNotVerifyTheRecordingLength);
      }
      await disk.write(key, complete);
      if (!_closed) stored(id);
      await disk.remove('part-$id');
    }
    await _request('POST', '$id/saved', {});
  }

  Future<void> run() async {
    if (_closed) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        final prefix = 'out-$owner-';
        final tasks = <String, Future<void> Function()>{};
        final keys = (await disk.keys()).toSet();
        // Expiry can remove the server inbox entry while a recipient is offline.
        // Wait for the authoritative inbox before discarding unfinished chunks.
        if (_hasInbox) {
          for (final key in keys.where((k) => k.startsWith('chunk-'))) {
            final id = key.substring(6, key.lastIndexOf('-'));
            if (!_inbox.containsKey(id)) await disk.remove(key);
          }
        }
        _cleanup.removeWhere(
          (id) =>
              !keys.contains('$prefix$id') &&
              !keys.contains('part-$id') &&
              !keys.contains('file-$id') &&
              !keys.any((key) => key.startsWith('chunk-$id-')) &&
              !keys.contains('image-$id') &&
              !keys.contains('link-$id') &&
              !keys.contains('seen-$owner-$id') &&
              !keys.contains('voice-$id') &&
              !keys.contains('video-$id'),
        );
        final purging = _cleanup.toSet();
        for (final id in purging) {
          tasks[id] = () => _purge(id);
        }
        for (final key in keys) {
          if (key.startsWith(prefix)) {
            final id = key.substring(prefix.length);
            if (!_revoked.contains(id)) tasks[id] = () => _send(id, key);
          }
        }
        for (final entry in _noteCards.entries.toList()) {
          final id = entry.key;
          if (keys.contains('link-$id') || _inbox.containsKey(id)) {
            _noteCards.remove(id);
            continue;
          }
          tasks[id] = () async {
            // A second offer can arrive while the first cache read is in flight.
            _noteCards.remove(id);
            try {
              await _sendCover(id, entry.value.key, entry.value.text);
            } catch (_) {
              _noteCards.putIfAbsent(id, () => entry.value);
              rethrow;
            }
          };
        }
        for (final e in _inbox.entries) {
          if (!_revoked.contains(e.key)) {
            tasks[e.key] = () => _receive(e.key, e.value);
          }
        }
        errors.removeWhere((id, _) => !tasks.containsKey(id));
        for (final entry in tasks.entries) {
          if (_closed) return;
          try {
            progress[entry.key] = 0;
            errors.remove(entry.key);
            _update();
            if (_revoked.contains(entry.key) && !purging.contains(entry.key)) {
              _again = true;
            } else {
              await entry.value();
            }
            progress.remove(entry.key);
          } catch (e) {
            diagnostics.add(
              _inbox.containsKey(entry.key)
                  ? Incident.downloadFailed
                  : Incident.sendFailed,
              error: e,
            );
            if (e is PhotoRequestError &&
                e.status == 413 &&
                keys.contains('file-${entry.key}') &&
                keys.contains('$prefix${entry.key}')) {
              await disk.remove('$prefix${entry.key}');
              await disk.remove('file-${entry.key}');
            }
            if (e is PhotoRequestError &&
                e.status == 404 &&
                _inbox[entry.key]?['fileName'] != null) {
              await _removeChunks(entry.key);
            }
            errors[entry.key] = switch (e) {
              PhotoRequestError(status: 413) => documentQuotaError,
              PhotoRequestError(status: 507) => strings.lowServerStorage,
              PhotoRequestError(status: 403 || 404) => strings.fileUnavailable,
              _ => strings.transferInterrupted,
            };
            progress.remove(entry.key);
          }
          _update();
        }
      } while (_again && !_closed);
    } catch (_) {
      /* Storage may be temporarily unavailable. Retry on resume. */
    } finally {
      _busy = false;
      _retry?.cancel();
      if (!_closed &&
          errors.values.any((error) => error != documentQuotaError)) {
        _retry = Timer(const Duration(seconds: 30), run);
      }
    }
  }

  @override
  void dispose() {
    _closed = true;
    _reconnect?.cancel();
    _retry?.cancel();
    _subscription?.cancel();
    _history?.cancel();
    _historyRetry?.cancel();
    _client.close();
    super.dispose();
  }
}

class PhotoRequestError implements Exception {
  const PhotoRequestError(this.status);
  final int status;
}
