import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'chat.dart';
import 'firebase_transport.dart';
import 'links.dart';
import 'link_service.dart';
import 'photo_storage.dart';
import 'photo_validation.dart';
import 'room_transport.dart';
import 'voice_audio.dart';

String _mediaKey(String id, {int? roundSeconds, int? voiceSeconds}) =>
    voiceSeconds != null
    ? 'voice-$id'
    : roundSeconds != null
    ? 'video-$id'
    : 'image-$id';

const _chunk = 512 * 1024;
final photoStorageProvider = Provider((ref) => PhotoStorage());
final photoSyncProvider = Provider<PhotoSync?>((ref) {
  final api = ref.watch(directTransportProvider);
  final owner = ref.watch(
    directChatProvider.select(
      (s) => s.connection == Connection.online ? s.number : null,
    ),
  );
  if (api is! FirebaseDirect || owner == null) return null;
  final sync = PhotoSync(
    api.apiHeaders,
    () => api.database
        .collection('subscribers/$owner/photoInbox')
        .snapshots()
        .map((snap) => {for (final doc in snap.docs) doc.id: doc.data()}),
    owner,
    ref.watch(photoStorageProvider),
    (id) {
      if (!ref.mounted) return;
      ref.invalidate(photoBytesProvider(id));
      ref.invalidate(videoBytesProvider(id));
      ref.invalidate(voiceBytesProvider(id));
      ref.invalidate(linkContentProvider(id));
      ref.invalidate(savedPhotosProvider);
    },
    decodeLink: ref.watch(linkServiceProvider)?.receive,
  );
  ref.onDispose(sync.dispose);
  ref.listen(
    directChatProvider.select((s) => s.removals.photos),
    (_, photos) => sync.revoke(photos),
    fireImmediately: true,
  );
  sync.start();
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
  }) : _client = client ?? http.Client();
  final Future<Map<String, String>> Function() headers;
  final Stream<Map<String, Map<String, dynamic>>> Function() inbox;
  final void Function(String) stored;
  final int owner;
  final PhotoStorage disk;
  final Future<LinkContent> Function(String, Uint8List, Map<String, dynamic>)?
  decodeLink;
  final http.Client _client;
  final _inbox = <String, Map<String, dynamic>>{};
  final progress = <String, double>{};
  final errors = <String, String>{};
  StreamSubscription<Object?>? _subscription;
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
    await disk.remove('link-$id');
    await disk.remove('seen-$owner-$id');
    if (!_closed) stored(id);
    _cleanup.remove(id);
  }

  void start() {
    _watchInbox();
    unawaited(run());
  }

  Timer? _reconnect;
  void _watchInbox() {
    _subscription = inbox().listen(
      (entries) {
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
  }) async {
    if (voiceSeconds != null &&
        (roundSeconds != null || voiceDuration(bytes) != voiceSeconds)) {
      throw const FormatException('Не удалось проверить голосовое сообщение.');
    }
    if (roundSeconds != null &&
        (roundSeconds < 1 || roundSeconds > maxRoundSeconds)) {
      throw const FormatException(
        'Кружочек должен длиться до $maxRoundSeconds секунд',
      );
    }
    if (bytes.isEmpty || bytes.length > maxPhotoSize) {
      throw const FormatException('Прикрепите файл размером до 10 МБ');
    }
    final id = const Uuid().v4();
    final key = _mediaKey(
      id,
      roundSeconds: roundSeconds,
      voiceSeconds: voiceSeconds,
    );
    await disk.write(key, bytes);
    final job = {
      'size': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'peer': ?peer,
      'group': ?group,
      'roundSeconds': ?roundSeconds,
      'voiceSeconds': ?voiceSeconds,
    };
    try {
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
    final bytes = await disk.read(
      _mediaKey(
        id,
        roundSeconds: job['roundSeconds'] as int?,
        voiceSeconds: job['voiceSeconds'] as int?,
      ),
    );
    if (bytes == null) {
      throw const FormatException('Локальная копия недоступна');
    }
    final params = {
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
    });
    await disk.remove(key);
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
          bytes.length > _chunk ||
          sha256.convert(bytes).toString() != meta['sha256']) {
        throw const FormatException('Ошибка проверки ссылки');
      }
      final content = await decodeLink!(id, bytes, meta);
      if (_closed || _revoked.contains(id)) return;
      await disk.write(key, content.encode());
      if (!_closed) stored(id);
    }
    if (await disk.read(marker) != null && !_revoked.contains(id)) {
      await _request('POST', '$id/read', {});
      await disk.remove(marker);
      _inbox.remove(id);
    }
  }

  Future<void> _receive(String id, Map<String, dynamic> meta) async {
    if (meta['link'] == true) return _receiveLink(id, meta);
    final size = meta['size'] as int;
    if (size <= 0 || size > maxPhotoSize) {
      throw const FormatException('Invalid size');
    }
    final voice = meta['voiceSeconds'] as int?;
    final key = _mediaKey(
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
        throw const FormatException('Ошибка проверки файла');
      }
      if (voice != null && voiceDuration(complete) != voice) {
        throw const FormatException('Ошибка проверки длительности записи');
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
        _cleanup.removeWhere(
          (id) =>
              !keys.contains('$prefix$id') &&
              !keys.contains('part-$id') &&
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
            errors[entry.key] = switch (e) {
              PhotoRequestError(status: 507) => 'На сервере мало места',
              PhotoRequestError(status: 403 || 404) => 'Файл недоступен',
              _ => 'Передача прервана',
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
      if (!_closed && errors.isNotEmpty) {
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
    _client.close();
    super.dispose();
  }
}

class PhotoRequestError implements Exception {
  const PhotoRequestError(this.status);
  final int status;
}
