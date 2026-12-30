import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart'
    show Timestamp, FirebaseException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'localization.dart';
import 'chat.dart';
import 'diagnostics.dart';
import 'chat_file.dart';
import 'groups.dart';
import 'link_service.dart';
import 'links.dart';
import 'photo_storage.dart';
import 'photo_transfer.dart';
import 'room_transport.dart';

// Production provides the same private file store / IndexedDB as attachments.
final outboxDiskProvider = Provider<PhotoStorage?>((ref) => null);
final outboxProvider =
    NotifierProvider.family<Outbox, List<QueuedMessage>, int>(Outbox.new);

class QueuedMessage implements ChatEntry {
  QueuedMessage(this.recordId, this.data);
  final String recordId;
  // Group text uses a 20-character Firestore ID, links require a UUID.
  String get id => data['wireId'] as String? ?? recordId;
  String get localId => data['draftId'] as String? ?? id;
  final Map<String, dynamic> data;
  @override
  DateTime get time => DateTime.fromMicrosecondsSinceEpoch(data['time'] as int);
  int? get peer => data['peer'] as int?;
  String? get group => data['group'] as String?;
  String? get reply => data['replyTo'] as String?;
  String get body => data['body'] as String? ?? '';
  String get target => group == null ? 'peer-$peer' : 'group-$group';
  bool get link => data['link'] == true;
  bool get media => data.containsKey('size');
  int? get voice => data['voiceSeconds'] as int?;
  int? get round => data['roundSeconds'] as int?;
  ChatFile? get file => data['fileName'] == null
      ? null
      : ChatFile(data['fileName'] as String, data['size'] as int);
  String get localFile => link
      ? 'link-$localId'
      : mediaKey(
          id,
          roundSeconds: round,
          voiceSeconds: voice,
          fileName: file?.name,
        );
  String? get failure => data['failure'] as String?;
  bool sending = false;
  bool sent = false;
  bool editing = false;
  bool get editable =>
      !media && !sending && !sent && !editing && failure == null;
  GroupSession get session => (
    id: group!,
    name: data['author'] as String,
    joinedAt: Timestamp(data['seconds'] as int, data['nanos'] as int),
  );
}

class Outbox extends Notifier<List<QueuedMessage>> {
  Outbox(this.owner);
  final int owner;
  late final PhotoStorage? _disk;
  Future<void>? _loaded;
  Timer? _storageRetry;
  Future<void> _writes = Future.value();
  final _busy = <String>{};
  final _retry = <String, Timer>{};
  final _delays = <String, int>{};
  int _last = 0;
  String get _prefix => 'queue-$owner-';

  @override
  List<QueuedMessage> build() {
    _disk = ref.read(outboxDiskProvider);
    ref.onDispose(() {
      _storageRetry?.cancel();
      for (final timer in _retry.values) {
        timer.cancel();
      }
    });
    ref.listen(directChatProvider, (previous, next) {
      if (next.number != owner || next.connection != Connection.online) return;
      if (state.isNotEmpty && !identical(previous?.messages, next.messages)) {
        _received(next.messages);
      }
      if (previous?.connection != Connection.online) resume();
    });
    _load();
    return const [];
  }

  void _load() {
    _storageRetry?.cancel();
    _loaded = _restore().catchError((Object _) {
      if (!ref.mounted) return;
      _loaded = null;
      _storageRetry = Timer(const Duration(seconds: 10), _load);
    });
  }

  Future<void> _restore() async {
    final disk = _disk;
    if (disk == null) return;
    final restored = <QueuedMessage>[];
    for (final key in await disk.keys()) {
      if (!key.startsWith(_prefix)) continue;
      final id = key.substring(_prefix.length);
      final raw = await disk.read(key);
      if (raw == null) continue;
      try {
        final data = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
        final job = QueuedMessage(id, data);
        if ((job.peer == null) == (job.group == null) ||
            (job.group != null && job.session.id.isEmpty) ||
            (job.media && (data['size'] as int) <= 0) ||
            (!job.media && !job.link && job.body.isEmpty)) {
          continue;
        }
        if (job.time.microsecondsSinceEpoch > _last) {
          _last = job.time.microsecondsSinceEpoch;
        }
        restored.add(job);
      } on Object {
        // A damaged record must not prevent unrelated chats from resuming.
      }
    }
    if (!ref.mounted) return;
    state = restored..sort((a, b) => a.time.compareTo(b.time));
    _received(ref.read(directChatProvider).messages);
    _pump();
  }

  Future<void> _save(QueuedMessage job) async {
    await _disk?.write(
      '$_prefix${job.recordId}',
      utf8.encode(jsonEncode(job.data)),
    );
  }

  Future<void> enqueue({
    int? peer,
    GroupSession? session,
    String? body,
    String? replyTo,
    LinkContent? link,
    bool needsPreview = false,
    String? mediaId,
    Map<String, dynamic>? media,
  }) async {
    if (_loaded == null) _load();
    await _loaded;
    if (_loaded == null) throw FormatException(strings.queueUnavailable);
    if (!ref.mounted ||
        ref.read(directChatProvider).number != owner ||
        (peer == null) == (session == null)) {
      throw FormatException(strings.noAccessToThisChat);
    }
    final uuid = mediaId ?? const Uuid().v4();
    final id = session != null && media == null && link == null
        ? uuid.replaceAll('-', '').substring(0, 20)
        : uuid;
    final now = DateTime.now().microsecondsSinceEpoch;
    _last = now > _last ? now : _last + 1;
    final job = QueuedMessage(id, {
      ...?media,
      'time': _last,
      'peer': ?peer,
      'group': ?session?.id,
      'author': ?session?.name,
      'seconds': ?session?.joinedAt.seconds,
      'nanos': ?session?.joinedAt.nanoseconds,
      'body': ?body,
      'replyTo': ?replyTo,
      if (link != null) 'link': true,
      if (needsPreview) 'preview': true,
    });
    // Serialize local commits, not network requests. A slower write must
    // never let a later message jump ahead of its predecessor.
    final disk = link == null ? null : ref.read(photoStorageProvider);
    final commit = _writes.then((_) async {
      if (disk != null) await disk.write(job.localFile, link!.encode());
      try {
        await _save(job);
      } catch (_) {
        await disk?.remove(job.localFile);
        rethrow;
      }
      if (!ref.mounted) return;
      state = [...state, job];
      _pump();
    });
    _writes = commit.catchError((Object _) {});
    await commit;
  }

  void _received(List<Message> messages) {
    final ids = {
      for (final message in messages)
        if (message.sender == owner)
          (
            message.recipient,
            message.token ?? message.photoId ?? message.linkId,
          ),
    };
    for (final job in state) {
      final peer = job.peer;
      if (peer != null && ids.contains((peer, job.id))) _forget(job);
    }
  }

  void receivedGroup(String group, List<GroupPost> posts) {
    if (!ref.mounted || state.isEmpty) return;
    final ids = {
      for (final post in posts)
        if (post.sender == owner && post.sentAt != null)
          post.photoId ?? post.linkId ?? post.id,
    };
    for (final job in state) {
      if (job.group == group && ids.contains(job.id)) _forget(job);
    }
  }

  Future<void> _clear(QueuedMessage job) async {
    await _disk?.remove('$_prefix${job.recordId}');
    if (job.link) {
      await _disk?.remove('packet-$owner-${job.localId}');
      if (job.localId != job.id) await _disk?.remove(job.localFile);
    }
  }

  bool beginEdit(QueuedMessage job) {
    if (!ref.mounted || !job.editable || !state.contains(job)) return false;
    job.editing = true;
    state = [...state];
    return true;
  }

  void endEdit(QueuedMessage job) {
    if (!job.editing) return;
    job.editing = false;
    // Closing a route can release the edit while Flutter disposes widgets.
    scheduleMicrotask(() {
      if (!ref.mounted || !state.contains(job)) return;
      state = [...state];
      _pump();
    });
  }

  Future<void> edit(
    QueuedMessage job,
    String text, {
    LinkContent? link,
    bool needsPreview = false,
  }) async {
    final body = text.trim();
    if (!ref.mounted ||
        !job.editing ||
        job.sending ||
        !state.contains(job) ||
        ref.read(directChatProvider).number != owner ||
        body.isEmpty ||
        (link != null && link.text != body)) {
      throw FormatException(strings.messageUnavailable);
    }
    final disk = ref.read(photoStorageProvider);
    final data = Map.of(job.data)
      ..remove('link')
      ..remove('preview')
      ..remove('draftId')
      ..['body'] = body;
    if (job.group != null && job.link != (link != null)) {
      final uuid = const Uuid().v4();
      data['wireId'] = link == null
          ? uuid.replaceAll('-', '').substring(0, 20)
          : uuid;
    }
    if (link != null) {
      data['link'] = true;
      data['draftId'] = 'draft-${const Uuid().v4()}';
      if (needsPreview) data['preview'] = true;
    }
    final updated = QueuedMessage(job.recordId, data);
    job.sending = true;
    try {
      // Commit the new payload before switching the durable queue record.
      // A retry must never reuse the previous link's encrypted packet.
      if (link != null) await disk.write(updated.localFile, link.encode());
      try {
        if (!ref.mounted || !state.contains(job)) throw const FormatException();
        await _save(updated);
      } catch (_) {
        if (link != null) await disk.remove(updated.localFile);
        rethrow;
      }
      if (!ref.mounted) return;
      if (!state.contains(job)) {
        await _clear(updated);
        throw FormatException(strings.messageAlreadySent);
      }
      state = [for (final item in state) identical(item, job) ? updated : item];
      _reset(job.target);
      if (job.link) {
        await disk.remove(job.localFile).catchError((Object _) {});
        await disk
            .remove('packet-$owner-${job.localId}')
            .catchError((Object _) {});
      }
    } finally {
      job.sending = false;
      _pump();
    }
  }

  void _forget(QueuedMessage job, {bool cleared = false}) {
    state = [...state]..remove(job);
    if (!cleared && !job.sent) {
      unawaited(_clear(job).catchError((Object _) {}));
    }
    _reset(job.target);
    scheduleMicrotask(_pump);
  }

  Future<void> cancel(QueuedMessage job) async {
    if (job.editing || job.sending || job.sent || !state.contains(job)) return;
    job.sending = true;
    try {
      await _clear(job);
      if (!ref.mounted) return;
      _forget(job, cleared: true);
      if (job.media || job.link) {
        await ref.read(photoStorageProvider).remove(job.localFile);
        if (ref.mounted) ref.invalidate(savedPhotosProvider);
      }
    } finally {
      job.sending = false;
    }
  }

  void _reset(String target) {
    _retry.remove(target)?.cancel();
    _delays.remove(target);
  }

  void resume() {
    if (_loaded == null) _load();
    for (final target in _retry.keys.toList()) {
      _reset(target);
    }
    _pump();
  }

  bool get _online {
    if (!ref.mounted) return false;
    final chat = ref.read(directChatProvider);
    return chat.connection == Connection.online && chat.number == owner;
  }

  void _pump() {
    if (!_online) return;
    final seen = <String>{};
    for (final job in state) {
      if (job.sent || job.failure != null || !seen.add(job.target)) continue;
      if (job.editing ||
          job.sending ||
          _retry.containsKey(job.target) ||
          !_busy.add(job.target)) {
        continue;
      }
      job.sending = true;
      unawaited(_run(job));
    }
  }

  Future<void> _run(QueuedMessage job) async {
    final key = job.target;
    try {
      await _publish(job);
      if (!ref.mounted) return;
      _reset(key);
      job.sent = true;
      if (state.contains(job)) await _clear(job);
      if (ref.mounted &&
          job.peer == owner &&
          job.media &&
          state.contains(job)) {
        _forget(job, cleared: true);
      }
      if (ref.mounted && job.peer != null && job.peer != owner && _online) {
        unawaited(ref.read(directChatProvider.notifier).refreshInbox());
      }
    } catch (error) {
      if (!ref.mounted || !state.contains(job) || job.sent) return;
      diagnostics.add(Incident.sendFailed, error: error);
      final failure = _permanent(error);
      if (failure != null && _online) {
        job.data['failure'] = failure;
        await _save(job).catchError((Object _) {});
      } else {
        final seconds = _delays[key] ?? 2;
        _delays[key] = (seconds * 2).clamp(2, 60);
        _retry[key] = Timer(Duration(seconds: seconds), () {
          _retry.remove(key);
          _pump();
        });
      }
    } finally {
      _busy.remove(key);
      job.sending = false;
      if (ref.mounted) {
        state = [...state];
        _pump();
      }
    }
  }

  String? _permanent(Object error) => switch (error) {
    PhotoRequestError(status: 413) => documentQuotaError,
    PhotoRequestError(status: 400 || 403 || 404 || 409 || 422) ||
    FirebaseException(
      code: 'permission-denied' || 'invalid-argument' || 'not-found',
    ) ||
    LinkConflict() ||
    SubscriberBanned() => strings.sendingUnavailable,
    FormatException(message: 'Disconnected' || 'App Check unavailable') => null,
    FormatException() => strings.couldNotSendMessage,
    _ => null,
  };

  Future<void> _publish(QueuedMessage job) async {
    if (job.media) {
      final sync = ref.read(photoSyncProvider);
      if (sync == null) throw const FormatException('Disconnected');
      await sync.publishQueued(job.id, job.data);
    } else if (job.link) {
      await _publishLink(job);
    } else if (job.peer != null) {
      await ref
          .read(directTransportProvider)
          .sendTo(job.peer!, job.id, job.body, replyTo: job.reply);
    } else {
      final groups = ref.read(groupStoreProvider);
      if (groups == null) throw const FormatException('Disconnected');
      await groups.send(job.session, job.id, job.body, replyTo: job.reply);
    }
  }

  Future<void> _publishLink(QueuedMessage job) async {
    final service = ref.read(linkServiceProvider);
    if (service == null) throw const FormatException('Disconnected');
    final disk = ref.read(photoStorageProvider);
    final bytes = await disk.read(job.localFile);
    if (bytes == null) throw const FormatException('Missing link');
    var content = LinkContent.decode(bytes);
    final key = 'packet-$owner-${job.localId}';
    final packet = await disk.read(key);
    if (packet == null && job.data['preview'] == true) {
      try {
        content = LinkContent.fromPreview(
          content.text,
          await service.preview(content.first),
        );
        await disk.write(job.localFile, content.encode());
        if (ref.mounted) ref.invalidate(linkContentProvider(job.localId));
      } on Exception {
        // Preview is optional.
      }
    }
    if (!_online) throw const FormatException('Disconnected');
    final link = await service.prepare(
      content,
      id: job.id,
      packetBytes: packet,
      peer: job.peer,
      group: job.group,
      replyTo: job.reply,
    );
    if (packet == null) await disk.write(key, link.bytes);
    if (!_online) throw const FormatException('Disconnected');
    await service.publish(link, disk);
    if (ref.mounted) ref.invalidate(linkContentProvider(job.id));
  }
}
