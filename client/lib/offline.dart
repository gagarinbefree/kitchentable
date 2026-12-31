import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat.dart';
import 'chat_file.dart';
import 'groups.dart';
import 'photo_storage.dart';
import 'room_transport.dart';

final offlineProvider = Provider<OfflineStore?>((ref) => null);
const historyPageSize = 40;

typedef Json = Map<String, dynamic>;
List<int>? stamp(Timestamp? t) => t == null ? null : [t.seconds, t.nanoseconds];
Timestamp? timestamp(dynamic t) =>
    t == null ? null : Timestamp(t[0] as int, t[1] as int);
Map<String, T> stringKeys<T>(Map<int, T> map) => {
  for (final e in map.entries) e.key.toString(): e.value,
};
Map<int, T> intKeys<T>(dynamic map) => {
  for (final e in (map as Json).entries) int.parse(e.key): e.value as T,
};

Json encodeMessage(Message m) => {
  'id': m.id,
  'from': m.sender,
  'to': m.recipient,
  'text': m.text,
  'time': m.time.microsecondsSinceEpoch,
  'token': ?m.token,
  'photo': ?m.photoId,
  'fileName': ?m.file?.name,
  'fileSize': ?m.file?.size,
  'link': ?m.linkId,
  'round': ?m.roundSeconds,
  'voice': ?m.voiceSeconds,
  'reply': ?m.replyTo,
  'doc': ?m.documentId,
  'revision': m.revision,
  'encrypted': m.encrypted,
  if (m.review case final r?)
    'review': [
      r.id,
      r.requester,
      r.target,
      r.status,
      r.expiresAt.millisecondsSinceEpoch,
    ],
};
Message decodeMessage(Json m) {
  final r = m['review'] as List?;
  return Message(
    m['id'],
    m['from'],
    m['text'],
    DateTime.fromMicrosecondsSinceEpoch(m['time']),
    recipient: m['to'],
    token: m['token'],
    photoId: m['photo'],
    file: ChatFile.parse(m),
    linkId: m['link'],
    roundSeconds: m['round'],
    voiceSeconds: m['voice'],
    replyTo: m['reply'],
    documentId: m['doc'],
    revision: m['revision'],
    encrypted: m['encrypted'],
    review: r == null
        ? null
        : ContactReview(
            r[0],
            r[1],
            r[2],
            r[3],
            DateTime.fromMillisecondsSinceEpoch(r[4]),
          ),
  );
}

Json encodeSession(GroupSession s) => {
  'id': s.id,
  'joined': stamp(s.joinedAt),
  'name': s.name,
};
GroupSession decodeSession(Json s) => (
  id: s['id'] as String,
  joinedAt: timestamp(s['joined'])!,
  name: s['name'] as String,
);
Json encodePost(GroupPost p) => {
  'id': p.id,
  'sender': p.sender,
  'author': p.author,
  'body': p.body,
  'bodyEn': ?p.bodyEn,
  if (p.release) 'release': true,
  'joined': p.joined,
  'votes': stringKeys(p.reactions),
  'revision': p.revision,
  'encrypted': p.encrypted,
  'photo': ?p.photoId,
  'fileName': ?p.file?.name,
  'fileSize': ?p.file?.size,
  'link': ?p.linkId,
  'round': ?p.roundSeconds,
  'voice': ?p.voiceSeconds,
  'reply': ?p.replyTo,
  'sent': stamp(p.sentAt),
};
GroupPost decodePost(Json p) => (
  id: p['id'] as String,
  sender: p['sender'] as int,
  author: p['author'] as String,
  body: p['body'] as String,
  bodyEn: p['bodyEn'] as String?,
  release: releasePost(p),
  joined: p['joined'] as bool,
  reactions: intKeys<int>(p['votes']),
  revision: p['revision'] as int,
  encrypted: p['encrypted'] as bool,
  photoId: p['photo'] as String?,
  file: ChatFile.parse(p),
  linkId: p['link'] as String?,
  roundSeconds: p['round'] as int?,
  voiceSeconds: p['voice'] as int?,
  replyTo: p['reply'] as String?,
  sentAt: timestamp(p['sent']),
);

class GroupArchive {
  GroupArchive(this.changed);
  final void Function() changed;
  List<GroupEntry> entries = [];
  final details = <String, GroupDetails?>{};
  final posts = <GroupSession, List<GroupPost>>{};
  final unread = <String, int>{};

  void retain(List<GroupEntry> current) {
    final active = current.map((e) => e.session).toSet();
    final ids = current.map((e) => e.id).toSet();
    posts.removeWhere((s, _) => !active.contains(s));
    details.removeWhere((id, _) => !ids.contains(id));
    unread.removeWhere((id, _) => !ids.contains(id));
    entries = current;
    changed();
  }

  // Firestore pages are newest first. Replace the covered time range, including
  // deletions, without truncating older pages when only the preview is read.
  void update(GroupSession session, List<GroupPost> page, int limit) {
    final last = page.lastOrNull;
    final older = posts[session] ?? const <GroupPost>[];
    final ids = page.map((p) => p.id).toSet();
    posts[session] = [
      ...page,
      if (page.length == limit && last?.sentAt != null)
        for (final p in older)
          if (!ids.contains(p.id) &&
              p.sentAt != null &&
              (p.sentAt!.compareTo(last!.sentAt!) < 0 ||
                  (p.sentAt == last.sentAt && p.id.compareTo(last.id) < 0)))
            p,
    ];
    changed();
  }

  List<Json> encode() => [
    for (final e in entries)
      {
        'id': e.id,
        'inviter': e.inviter,
        'invited': e.invitedAt?.millisecondsSinceEpoch,
        'read': stamp(e.readAt),
        'readId': e.readId,
        'unread': unread[e.id],
        if (details[e.id] case final d?) 'details': [d.title, d.owner],
        if (e.session case final s?) ...{
          'session': encodeSession(s),
          'posts': posts[s]?.map(encodePost).toList() ?? [],
        },
      },
  ];
  void restore(List data) {
    for (final e in data.cast<Json>()) {
      final id = e['id'] as String;
      final s = e['session'] == null ? null : decodeSession(e['session']);
      entries.add(
        GroupEntry(
          id,
          session: s,
          inviter: e['inviter'],
          invitedAt: e['invited'] == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(e['invited']),
          readAt: timestamp(e['read']),
          readId: e['readId'],
        ),
      );
      if (e['details'] case final List d) {
        details[id] = (title: d[0] as String, owner: d[1] as int);
      }
      if (e['unread'] case final int value) unread[id] = value;
      if (s != null) {
        posts[s] = (e['posts'] as List).cast<Json>().map(decodePost).toList();
      }
    }
  }
}

// Each section is authenticated separately. Only the local installation can
// open it. No snapshot or key is included in device-to-device media transfer.
class OfflineStore {
  OfflineStore._(this.disk, String credential)
    : _key = SecretKey(
        sha256.convert(utf8.encode('local-history/v1/$credential')).bytes,
      ),
      _prefix =
          'offline-${sha256.convert(utf8.encode('local-id/$credential'))}-';
  final PhotoStorage disk;
  final String _prefix;
  final SecretKey _key;
  final _cipher = AesGcm.with256bits();
  ChatState? initial;
  final _archives = <int, GroupArchive>{};
  final extra = <String, dynamic>{};
  List<Json> pending = [];
  final _writers = <String, Future<void>>{};
  final _dirty = <String, Object Function()>{};
  GroupArchive groups(int owner) => _archives.putIfAbsent(
    owner,
    () => GroupArchive(() {
      _schedule('groups-$owner', () => _archives[owner]!.encode());
    }),
  );

  static Future<OfflineStore> open(PhotoStorage disk, String credential) async {
    final store = OfflineStore._(disk, credential);
    try {
      final d = await store._read('chat') as Json?;
      if (d == null) return store;
      if (d['banned'] == true) {
        store.initial = const ChatState([], Connection.banned);
        return store;
      }
      final owner = d['owner'] as int;
      store.initial = ChatState(
        (d['rows'] as List).cast<Json>().map(decodeMessage).toList(),
        Connection.offline,
        owner,
        (d['contacts'] as List).cast<int>(),
        intKeys<String>(d['names']),
        MessageRemovals(reactions: intKeys<int>(d['votes'])),
      );
      store.pending = ((await store._read('actions-$owner') as List?) ?? [])
          .cast<Json>()
          .toList();
      store.extra.addAll((await store._read('extra-$owner') as Json?) ?? {});
      store
          .groups(owner)
          .restore((await store._read('groups-$owner') as List?) ?? []);
    } catch (_) {
      // Invalid cached records must never prevent an authenticated fresh sync.
    }
    return store;
  }

  Future<Object?> _read(String name) async {
    final data = await disk.read('$_prefix$name');
    if (data == null) return null;
    final box = SecretBox.fromConcatenation(
      data,
      nonceLength: 12,
      macLength: 16,
    );
    return jsonDecode(
      utf8.decode(
        await _cipher.decrypt(box, secretKey: _key, aad: utf8.encode(name)),
      ),
    );
  }

  Future<void> _write(String name, Object data) async {
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(data)),
      secretKey: _key,
      aad: utf8.encode(name),
    );
    await disk.write('$_prefix$name', box.concatenation());
  }

  // The chosen image stays on this installation, outside the notes feed
  // and the small encrypted queue that is rewritten on each action.
  Future<Json?> readNoteCard(int owner, String id) async =>
      await _read('note-card-$owner-$id') as Json?;

  Future<void> writeNoteCard(int owner, String id, Json? card) {
    final name = 'note-card-$owner-$id';
    return card == null ? disk.remove('$_prefix$name') : _write(name, card);
  }

  Future<void> saveActions(int owner, List<Json> values) async {
    await _write('actions-$owner', values);
    pending = values;
  }

  void remember(int owner, String id, Object value) {
    extra[id] = value;
    _schedule('extra-$owner', () => extra);
  }

  void capture(ChatState chat) {
    if (chat.connection == Connection.banned) {
      initial = chat;
      pending = [];
      extra.clear();
      _archives.clear();
      _schedule('chat', () => {'banned': true});
      return;
    }
    if (chat.number == null || chat.connection != Connection.online) return;
    if (initial?.number != chat.number) {
      pending = [];
      extra.clear();
    }
    initial = ChatState(
      chat.messages,
      Connection.offline,
      chat.number,
      chat.contacts,
      chat.groupNames,
      chat.removals,
    );
    _schedule(
      'chat',
      () => {
        'owner': chat.number,
        'contacts': chat.contacts,
        'names': stringKeys(chat.groupNames),
        'votes': stringKeys(chat.removals.reactions),
        'rows': chat.messages.map(encodeMessage).toList(),
      },
    );
  }

  // Serialize writes per file and coalesce snapshots during a burst of events.
  void _schedule(String name, Object Function() snapshot) {
    _dirty[name] = snapshot;
    _writers[name] ??= Future.microtask(() async {
      try {
        while (_dirty.containsKey(name)) {
          final value = _dirty.remove(name)!;
          try {
            await _write(name, value());
          } catch (_) {
            /* Retry on next snapshot. */
          }
        }
      } finally {
        _writers.remove(name);
      }
    });
  }

  Future<void> flush() async {
    while (_writers.isNotEmpty) {
      await Future.wait(_writers.values.toList());
    }
  }
}
