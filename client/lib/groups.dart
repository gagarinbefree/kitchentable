import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'localization.dart';
import 'diagnostics.dart';
import 'chat.dart';
import 'offline.dart';
import 'outbox.dart';
import 'chat_file.dart';
import 'firebase_transport.dart';
import 'firebase_encryption.dart';
import 'message_cipher.dart';
import 'secure_messages.dart';
import 'room_transport.dart'
    show
        administratorNumber,
        initialAdministratorName,
        ChangeRejected,
        attachmentLabel;

const newsGroupId = 'KitchenTableNews0001';

class GroupEntry {
  const GroupEntry(
    this.id, {
    this.inviter,
    this.invitedAt,
    this.session,
    this.readAt,
    this.readId,
  });
  final GroupSession? session;
  final Timestamp? readAt;
  final String? readId;
  final String id;
  final int? inviter;
  final DateTime? invitedAt;

  bool hasRead(GroupPost post) {
    final cursor = readAt;
    final at = post.sentAt;
    if (readId == post.id) return true;
    if (cursor == null || at == null) return false;
    return cursor.compareTo(at) > 0 ||
        (cursor == at && (readId ?? '').compareTo(post.id) >= 0);
  }
}

typedef GroupSession = ({String id, Timestamp joinedAt, String name});
typedef GroupPost = ({
  String id,
  int sender,
  String author,
  String body,
  String? bodyEn,
  bool release,
  bool joined,
  Map<int, int> reactions,
  int revision,
  bool encrypted,
  String? photoId,
  ChatFile? file,
  String? linkId,
  int? roundSeconds,
  int? voiceSeconds,
  String? replyTo,
  Timestamp? sentAt,
});

// Translate only typed events and the alternative text of an unedited
// announcement. User text and the offline cache always retain the original.
extension GroupPostDisplay on GroupPost {
  bool incomingFor(String group, int owner) =>
      sender != owner ||
      (group == newsGroupId && sender == administratorNumber && release);

  String get displayBody {
    if (joined) {
      // Preserve older wording on Russian devices, including cached events.
      return strings.localeName == 'ru' ? body : strings.invitationAccepted;
    }
    if (strings.localeName == 'en' && revision == 0 && bodyEn != null) {
      return bodyEn!;
    }
    return attachmentLabel(
      body,
      photoId: photoId,
      linkId: linkId,
      roundSeconds: roundSeconds,
      voiceSeconds: voiceSeconds,
      file: file,
    );
  }

  String get displayAuthor => memberLabel(sender, author);
}

String memberLabel(int number, String? name) =>
    name == null || name == russianStrings.contactNumberLabel(number)
    ? strings.contactNumberLabel(number)
    : name;

String groupLabel(String id, String title) =>
    id == newsGroupId && title == russianStrings.newsTitle
    ? strings.newsTitle
    : title;

typedef GroupHistory = ({GroupSession session, int limit});

final groupArchiveProvider = Provider((ref) {
  final owner = ref.watch(directChatProvider.select((s) => s.number));
  final local = ref.watch(offlineProvider);
  return owner == null || local == null
      ? GroupArchive(() {})
      : local.groups(owner);
});

AsyncValue<List<GroupPost>> _firstPage(Ref ref, GroupSession session) =>
    ref.watch(groupHistoryProvider((session: session, limit: historyPageSize)));

final groupHistoryProvider = StreamProvider.autoDispose
    .family<List<GroupPost>, GroupHistory>((ref, request) {
      final cache = ref.watch(groupArchiveProvider);
      final store = ref.watch(groupStoreProvider);
      final session = request.session;
      final cached = cache.posts[session] ?? const <GroupPost>[];
      if (store == null) {
        return Stream.value(cached.take(request.limit).toList());
      }
      // Reconcile previously downloaded pages when reconnecting. A removed
      // post may have been outside the first page when the device went offline.
      final fetched = cached.length > request.limit
          ? cached.length
          : request.limit;
      return store.history(session, fetched).map((page) {
        cache.update(session, page, fetched);
        final number = ref.read(directChatProvider).number;
        if (number != null) {
          ref
              .read(outboxProvider(number).notifier)
              .receivedGroup(session.id, page);
        }
        return page.take(request.limit).toList();
      });
    });

// Used only for an original outside the loaded history page.
final groupSourceProvider = StreamProvider.autoDispose
    .family<GroupPost?, ({GroupSession session, String id})>(
      (ref, request) =>
          ref.watch(groupStoreProvider)?.source(request.session, request.id) ??
          Stream.value(
            ref
                .watch(groupArchiveProvider)
                .posts[request.session]
                ?.where((p) => p.id == request.id)
                .firstOrNull,
          ),
    );

typedef UnreadRange = ({
  GroupSession session,
  Timestamp? since,
  String? sinceId,
  Timestamp end,
  String endId,
});

// Older server announcements had a translated body but no release flag.
// Neither field can be supplied by clients writing group messages.
bool releasePost(Map<String, dynamic> data) =>
    data['sender'] == administratorNumber &&
    (data['release'] == true ||
        (data['release'] == null && data['bodyEn'] is String));

int? unreadNews(List<GroupPost> page, UnreadRange range, int owner) {
  final start = page.indexWhere((post) => post.id == range.endId);
  if (start < 0) return null;
  final cursor = GroupEntry(
    newsGroupId,
    readAt: range.since,
    readId: range.sinceId,
  );
  var count = 0;
  for (final post in page.skip(start)) {
    if (cursor.hasRead(post)) return count;
    if (post.incomingFor(newsGroupId, owner)) count++;
  }
  // An older unread tail may extend beyond the loaded page.
  return page.length < historyPageSize ? count : null;
}

final groupUnreadProvider = FutureProvider.autoDispose.family<int, UnreadRange>(
  (ref, range) {
    ref.watch(
      directChatProvider.select((s) => s.removals.groups[range.session.id]),
    );
    final cache = ref.watch(groupArchiveProvider);
    final id = range.session.id;
    final store = ref.watch(groupStoreProvider);
    if (id == newsGroupId) {
      final owner = ref.watch(directChatProvider.select((s) => s.number));
      final page = _firstPage(ref, range.session).value;
      if (page != null && owner != null) {
        final count = unreadNews(page, range, owner);
        if (count != null) return count;
      }
    }
    if (store == null) return cache.unread[id] ?? 0;
    return store.unread(range).then((total) {
      if (ref.mounted) {
        cache.unread[id] = total;
        cache.changed();
      }
      return total;
    });
  },
);

// Two contact reads per guest, plus group and membership checks in one commit.
const maxInitialGuests = 8;
bool validGroupName(String name) =>
    name.trim().isNotEmpty && utf8.encode(name.trim()).length <= 256;

abstract interface class GroupStore {
  Stream<List<GroupPost>> history(GroupSession session, int limit);
  Stream<GroupPost?> source(GroupSession session, String id);
  Future<void> send(
    GroupSession session,
    String id,
    String body, {
    String? replyTo,
  });
  Future<void> markRead(GroupSession session, GroupPost post);
  Future<int> unread(UnreadRange range);
  String newId();
  Stream<List<GroupEntry>> entries();
  Stream<GroupDetails?> details(String id);
  Stream<Map<int, String?>> roster(String id, {required bool owner});
  Future<void> rename(String id, String title);
  Future<void> invite(String id, int peer);
  Future<void> removeMember(String id, int peer, {required bool pending});
  Future<void> deleteGroup(String id);
  Future<void> create(String id, String title, List<int> guests, String name);
  Future<void> respond(GroupEntry invitation, {String? name});
}

final groupStoreProvider = Provider<GroupStore?>((ref) {
  final number = ref.watch(
    directChatProvider.select(
      (s) => s.connection == Connection.online ? s.number : null,
    ),
  );
  final transport = ref.watch(directTransportProvider);
  return number != null && transport is FirebaseDirect
      ? FirebaseGroups(transport.database, number, transport.encryption)
      : null;
});
final groupEntriesProvider = StreamProvider.autoDispose<List<GroupEntry>>((
  ref,
) {
  final cache = ref.watch(groupArchiveProvider);
  final store = ref.watch(groupStoreProvider);
  if (store == null) return Stream.value(cache.entries);
  return store.entries().map((entries) {
    cache.retain(entries);
    return entries;
  });
});
typedef GroupDetails = ({String title, int owner});
final groupDetailsProvider = StreamProvider.autoDispose
    .family<GroupDetails?, String>((ref, id) {
      final cache = ref.watch(groupArchiveProvider);
      final store = ref.watch(groupStoreProvider);
      return store == null
          ? Stream.value(cache.details[id])
          : store.details(id).map((value) {
              cache.details[id] = value;
              cache.changed();
              return value;
            });
    });
final groupRosterProvider = StreamProvider.autoDispose
    .family<Map<int, String?>, ({String id, bool owner})>(
      (ref, key) =>
          ref.watch(groupStoreProvider)?.roster(key.id, owner: key.owner) ??
          const Stream.empty(),
    );

class FirebaseGroups implements GroupStore {
  FirebaseGroups(this.database, this.number, this.encryption);
  final FirebaseEncryption encryption;
  final FirebaseFirestore database;
  final int number;
  CollectionReference<Map<String, dynamic>> get _groups =>
      database.collection('groups');

  @override
  String newId() => _groups.doc().id;
  @override
  Stream<List<GroupEntry>> entries() => database
      .collectionGroup('groupMembers')
      .where('number', isEqualTo: number)
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache && !s.metadata.hasPendingWrites)
      .map((s) {
        final entries = [
          for (final d in s.docs)
            GroupEntry(
              d.reference.parent.parent!.id,
              session: d.data()['state'] == 'active'
                  ? (
                      id: d.reference.parent.parent!.id,
                      joinedAt: d.data()['joinedAt'] as Timestamp,
                      name: d.data()['displayName'] as String,
                    )
                  : null,
              readAt: d.data()['readAt'] as Timestamp?,
              readId: d.data()['readId'] as String?,
              inviter: d.data()['invitedBy'] as int?,
              invitedAt: (d.data()['invitedAt'] as Timestamp?)?.toDate(),
            ),
        ];
        if (!s.metadata.isFromCache &&
            !kIsWeb &&
            defaultTargetPlatform == TargetPlatform.android) {
          unawaited(_syncAndroidGroupReads(entries));
        }
        return entries;
      });

  Future<void> _syncAndroidGroupReads(List<GroupEntry> entries) async {
    try {
      await const MethodChannel('kitchentable/unread')
          .invokeMethod<void>('groupReads', {
            for (final entry in entries)
              if (entry.session != null)
                entry.id: entry.readAt?.millisecondsSinceEpoch ?? -1,
          });
    } on MissingPluginException {
      // The platform notification bridge is unavailable in headless tests.
    }
  }

  @override
  Stream<GroupDetails?> details(String id) => _groups
      .doc(id)
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache)
      .map((s) {
        final data = s.data();
        if (data == null ||
            data['deleting'] == true ||
            data['deleted'] == true) {
          return null;
        }
        return (title: data['title'] as String, owner: data['owner'] as int);
      });
  @override
  Stream<Map<int, String?>> roster(String id, {required bool owner}) {
    final members = _groups.doc(id).collection('groupMembers');
    if (id == newsGroupId && number != administratorNumber) {
      // The global audience is private. Readers see the publisher only.
      return Stream.value(const {
        administratorNumber: initialAdministratorName,
      });
    }
    return (owner && id != newsGroupId
            ? members
            : members.where('state', isEqualTo: 'active'))
        .snapshots()
        .map(
          (s) => {
            for (final d in s.docs)
              d.data()['number'] as int: d.data()['displayName'] as String?,
          },
        );
  }

  @override
  Future<void> rename(String id, String title) {
    if (!validGroupName(title)) throw const FormatException('Invalid title');
    return _groups.doc(id).update({'title': title.trim()});
  }

  @override
  Future<void> invite(String id, int peer) =>
      database.monitoredTransaction((tx) async {
        final member = _groups.doc(id).collection('groupMembers').doc('$peer');
        final current = await tx.get(member);
        if (id == newsGroupId) {
          if (number != administratorNumber || peer == administratorNumber) {
            throw const ChangeRejected();
          }
          if (current.data()?['state'] == 'active') return;
          tx.set(member, {
            'number': peer,
            'state': 'active',
            'displayName': 'Абонент $peer',
            'joinedAt': FieldValue.serverTimestamp(),
          });
          return;
        }
        if (current.exists) return;
        tx.set(member, {
          'number': peer,
          'state': 'invited',
          'invitedBy': number,
          'announceJoin': true,
          'invitedAt': FieldValue.serverTimestamp(),
        });
      });

  @override
  Future<void> removeMember(String id, int peer, {required bool pending}) =>
      database.monitoredTransaction((tx) async {
        final member = _groups.doc(id).collection('groupMembers').doc('$peer');
        final snapshot = await tx.get(member);
        if (!snapshot.exists) return;
        if (id == newsGroupId) {
          if (number != administratorNumber || peer == administratorNumber) {
            throw const ChangeRejected();
          }
          if (snapshot.data()?['state'] == 'active') {
            tx.set(member, {'state': 'excluded'});
          }
          return;
        }
        if (snapshot.data()?['state'] != (pending ? 'invited' : 'active')) {
          throw StateError('Membership changed');
        }
        tx.delete(member);
      });

  @override
  Future<void> deleteGroup(String id) =>
      _groups.doc(id).update({'deleting': true});

  Query<Map<String, dynamic>> _timeline(GroupSession s) => _groups
      .doc(s.id)
      .collection('messages')
      .where('sentAt', isGreaterThanOrEqualTo: s.joinedAt)
      .orderBy('sentAt', descending: true)
      .orderBy(FieldPath.documentId, descending: true);

  @override
  Stream<List<GroupPost>> history(GroupSession session, int limit) =>
      _timeline(session)
          .limit(limit)
          .snapshots(includeMetadataChanges: true)
          .where((s) => !s.metadata.isFromCache && !s.metadata.hasPendingWrites)
          .asyncMap(
            (s) => Future.wait(s.docs.map((doc) => _post(session.id, doc))),
          );

  Future<GroupPost> _post(
    String groupId,
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) async {
    final data = doc.data()!;
    return (
      id: doc.id,
      sender: data['sender'] as int,
      author: data['authorName'] as String,
      body: await encryption.read(
        MessageHeader.group(
          sender: data['sender'] as int,
          groupId: groupId,
          id: doc.id,
          replyTo: data['replyTo'] as String?,
        ),
        data,
      ),
      photoId: data['photoId'] as String?,
      file: ChatFile.parse(data),
      linkId: data['linkId'] as String?,
      roundSeconds: data['roundSeconds'] as int?,
      voiceSeconds: data['voiceSeconds'] as int?,
      replyTo: data['replyTo'] as String?,
      bodyEn: groupId == newsGroupId && data['sender'] == administratorNumber
          ? data['bodyEn'] as String?
          : null,
      release: groupId == newsGroupId && releasePost(data),
      joined: data['kind'] == 'memberJoined',
      reactions: {
        for (final entry in (data['reactions'] as Map? ?? const {}).entries)
          int.parse(entry.key as String): entry.value as int,
      },
      revision: data['revision'] as int? ?? 0,
      encrypted:
          data.containsKey('cipher') ||
          (data['linkId'] != null && data['linkEncrypted'] != false),
      sentAt: data['sentAt'] as Timestamp?,
    );
  }

  @override
  Stream<GroupPost?> source(GroupSession session, String id) async* {
    final doc = _groups.doc(session.id).collection('messages').doc(id);
    try {
      await for (final snapshot in doc.snapshots(
        includeMetadataChanges: true,
      )) {
        if (snapshot.metadata.isFromCache) continue;
        final post = snapshot.exists ? await _post(session.id, snapshot) : null;
        final at = post?.sentAt;
        yield post != null &&
                at != null &&
                at.compareTo(session.joinedAt) >= 0 &&
                !post.joined
            ? post
            : null;
      }
    } on FirebaseException catch (error) {
      // A removed post or one predating admission cannot be read. Do not retry.
      if (error.code != 'permission-denied') rethrow;
      yield null;
    }
  }

  @override
  Future<void> send(
    GroupSession session,
    String id,
    String body, {
    String? replyTo,
  }) async {
    if (session.id == newsGroupId && number != administratorNumber) {
      throw const ChangeRejected();
    }
    if (body.trim().isEmpty || body.length > 2000) {
      throw const FormatException('Invalid message');
    }
    final group = _groups.doc(session.id);
    final doc = group.collection('messages').doc(id);
    final secure = await encryption.forSending();
    final header = MessageHeader.group(
      sender: number,
      groupId: session.id,
      id: id,
      replyTo: replyTo,
    );
    final members = group.collection('groupMembers');
    try {
      await encryptedWrite<void, Transaction>(
        database.monitoredTransaction<void>,
        (tx) async {
          // A join updates the group document. A removal changes a member doc.
          // Either invalidates this snapshot before a stale send can commit.
          await tx.get(group);
          final active = await members
              .where('state', isEqualTo: 'active')
              .get(const GetOptions(source: Source.server));
          final peers = <int>{};
          for (final member in active.docs) {
            final current = (await tx.get(member.reference)).data();
            if (current?['state'] != 'active' ||
                current?['joinedAt'] != member.data()['joinedAt']) {
              throw const FormatException('Membership changed');
            }
            peers.add(current!['number'] as int);
            if (current['number'] == number &&
                current['joinedAt'] != session.joinedAt) {
              throw const FormatException('Membership changed');
            }
          }
          if (!peers.remove(number)) {
            throw const FormatException('Membership changed');
          }
          final payload = await secure.forSend(header, body, peers);
          tx.set(doc, {
            'sender': number,
            'authorName': session.name,
            ...payload,
            'replyTo': ?replyTo,
            'sentAt': FieldValue.serverTimestamp(),
          });
        },
      );
    } on FirebaseException {
      final stored = (await doc.get(const GetOptions(source: Source.server)))
          .data();
      if (stored == null ||
          stored['authorName'] != session.name ||
          !await secure.matches(header, stored, body)) {
        rethrow;
      }
    }
  }

  @override
  Future<void> markRead(GroupSession session, GroupPost post) async {
    final stamp = post.sentAt;
    if (stamp == null) return;
    final member = _groups
        .doc(session.id)
        .collection('groupMembers')
        .doc('$number');
    await database.monitoredTransaction((tx) async {
      final data = (await tx.get(member)).data();
      if (data?['joinedAt'] != session.joinedAt) return;
      final last = data?['readAt'] as Timestamp?;
      if (last != null &&
          (last.compareTo(stamp) > 0 ||
              (last == stamp &&
                  (data!['readId'] as String).compareTo(post.id) >= 0))) {
        return;
      }
      tx.update(member, {'readAt': stamp, 'readId': post.id});
    });
  }

  @override
  Future<int> unread(UnreadRange range) async {
    var query = _timeline(range.session).startAt([range.end, range.endId]);
    if (range.since != null) {
      query = query.endBefore([range.since, range.sinceId]);
    }
    if (range.session.id == newsGroupId) {
      // Only the administrator can write news. All posts are incoming
      // for readers, but the administrator counts just automated releases.
      if (number != administratorNumber) {
        return (await query.count().get()).count ?? 0;
      }
      var total = 0;
      while (true) {
        final page = await query
            .limit(100)
            .get(const GetOptions(source: Source.server));
        total += page.docs.where((doc) => releasePost(doc.data())).length;
        if (page.docs.length < 100) return total;
        final last = page.docs.last;
        query = query.startAfter([last.get('sentAt'), last.id]);
      }
    }
    final result = await Future.wait([
      query.count().get(),
      query.where('sender', isEqualTo: number).count().get(),
    ]);
    return (result.first.count ?? 0) - (result.last.count ?? 0);
  }

  Map<String, dynamic> _member(String name) => {
    'number': number,
    'state': 'active',
    'displayName': name,
    'joinedAt': FieldValue.serverTimestamp(),
  };

  @override
  Future<void> create(
    String id,
    String title,
    List<int> guests,
    String name,
  ) async {
    if (!validGroupName(title) ||
        !validGroupName(name) ||
        guests.isEmpty ||
        guests.length > maxInitialGuests ||
        guests.toSet().length != guests.length ||
        guests.any((n) => n <= 0 || n == number)) {
      throw const FormatException('Invalid group');
    }
    final group = _groups.doc(id);
    final memberships = group.collection('groupMembers');
    final self = memberships.doc('$number');
    await database.monitoredTransaction((tx) async {
      // A retry with the same generated ID may already have been committed.
      if ((await tx.get(self)).exists) return;
      tx.set(group, {
        'title': title.trim(),
        'owner': number,
        'firstGuest': guests.first,
        'createdAt': FieldValue.serverTimestamp(),
      });
      tx.set(self, _member(name));
      for (final guest in guests) {
        tx.set(memberships.doc('$guest'), {
          'number': guest,
          'state': 'invited',
          'invitedBy': number,
          'announceJoin': true,
          'invitedAt': FieldValue.serverTimestamp(),
        });
      }
    });
  }

  @override
  Future<void> respond(GroupEntry invitation, {String? name}) async {
    final group = _groups.doc(invitation.id);
    final self = group.collection('groupMembers').doc('$number');
    final notice = group.collection('messages').doc();
    await database.monitoredTransaction((tx) async {
      final current = (await tx.get(self)).data();
      if (name != null && current?['state'] == 'active') return;
      if (current == null ||
          current['state'] != 'invited' ||
          current['invitedBy'] != invitation.inviter ||
          (current['invitedAt'] as Timestamp).toDate() !=
              invitation.invitedAt) {
        throw const FormatException('Invitation changed');
      }
      if (name == null) {
        tx.delete(self);
      } else {
        tx.update(group, {'lastAdmission': FieldValue.serverTimestamp()});
        tx.set(self, {
          ..._member(name),
          'readAt': FieldValue.serverTimestamp(),
          'readId': notice.id,
        });
        tx.set(notice, {
          'kind': 'memberJoined',
          'sender': number,
          'authorName': name,
          'body': 'Приглашение принято',
          'sentAt': FieldValue.serverTimestamp(),
        });
      }
    });
  }
}
