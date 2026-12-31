import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'localization.dart';
import 'links.dart';
import 'chat.dart';
import 'deferred.dart';
import 'diagnostics.dart';
import 'firebase_transport.dart';
import 'message_cipher.dart';
import 'offline.dart';
import 'photo_transfer.dart';
import 'saved_covers.dart';
import 'room_transport.dart';
import 'secure_messages.dart';

export 'saved_covers.dart' show SavedCardKey;

abstract interface class SavedStore {
  Stream<List<Json>> notes(int owner, int limit);
  Stream<Json> profile(int owner);
  Future<void> save(int owner, Json action);
}

final savedStoreProvider = Provider<SavedStore?>((ref) {
  final api = ref.watch(directTransportProvider);
  return api is FirebaseDirect ? FirebaseSaved(api) : null;
});

// A namespace outside the group ID alphabet. Only the sender's history copy
// exists. Bind the document and its revision to the authenticated payload.
extension SavedCipher on MessageCipher {
  MessageHeader _header(String id, int revision) => MessageHeader.group(
    sender: number,
    groupId: 'saved/$number',
    id: '$id/$revision',
  );
  Future<String> sealNote(
    String id,
    int revision,
    String text,
    String? reply,
  ) async {
    final packet = await encrypt(
      _header(id, revision),
      jsonEncode([text, reply]),
      recipients: const {},
    );
    return (packet['boxes'] as Map)['$number'] as String;
  }

  Future<Json> openNote(String id, int revision, String box) async {
    final data = jsonDecode(
      await decrypt(_header(id, revision), {
        'v': 1,
        'boxes': {'$number': box},
      }),
    ) as List;
    return {'text': data.first as String, 'reply': data.last as String?};
  }
}

class FirebaseSaved implements SavedStore {
  FirebaseSaved(this.api);
  final FirebaseDirect api;

  DocumentReference<Json> _account(int owner) {
    if (api.number != owner) throw const ChangeRejected();
    return api.database.collection('subscribers').doc('$owner');
  }

  @override
  Stream<Json> profile(int owner) =>
      _account(owner)
          .collection('preferences')
          .doc('saved')
          .snapshots(includeMetadataChanges: true)
          .where((s) => !s.metadata.isFromCache && !s.metadata.hasPendingWrites)
          .map((s) => {...?s.data()}..remove('at'));

  @override
  Stream<List<Json>> notes(int owner, int limit) async* {
    final query = _account(owner)
        .collection('savedNotes')
        .orderBy('sentAt', descending: true)
        .limit(limit);
    final decoded = <String, (String, Json)>{};
    await for (final snap in query.snapshots(includeMetadataChanges: true)) {
      if (snap.metadata.isFromCache || snap.metadata.hasPendingWrites) continue;
      final rows = <Json>[];
      final ids = <String>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        final at = data.remove('sentAt') as Timestamp;
        final box = data.remove('box') as String?;
        final revision = data['revision'] as int? ?? 0;
        Json content = {'text': data['body']};
        if (box != null) {
          ids.add(doc.id);
          final cached = decoded[doc.id];
          if (cached != null &&
              cached.$1 == box &&
              cached.$2['revision'] == revision) {
            content = cached.$2;
          } else {
            final cipher = (await api.encryption.messages).cipher;
            try {
              content = await cipher.openNote(doc.id, revision, box);
              content['revision'] = revision;
              decoded[doc.id] = (box, content);
            } on Exception {
              content = {'text': unreadableMessage, 'unreadable': true};
            }
          }
        }
        rows.add({
          ...data,
          ...content,
          'id': doc.id,
          'time': at.microsecondsSinceEpoch,
        });
      }
      decoded.removeWhere((key, _) => !ids.contains(key));
      yield rows;
    }
  }

  @override
  Future<void> save(int owner, Json action) async {
    final account = _account(owner);
    final id = action['id'] as String;
    if (action['kind'] == 'savedProfile') {
      if (id != 'name' && id != 'photo') throw const ChangeRejected();
      await account.collection('preferences').doc('saved').set({
        id: action['value'],
        'at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      return;
    }
    if (action['media'] == true && action['remove'] == true) {
      await api.deleteMessage(id, group: 'saved');
      return;
    }
    final doc = account.collection('savedNotes').doc(id);
    final remove = action['remove'] == true;
    final revision = action['revision'] as int? ?? 0;
    final cipher = remove ? null : (await api.encryption.messages).cipher;
    final box = await cipher?.sealNote(
      id,
      revision,
      action['text'],
      action['reply'],
    );
    await api.database.monitoredTransaction<void>((tx) async {
      final current = (await tx.get(doc)).data();
      if (current != null && current['box'] == null) {
        throw const ChangeRejected();
      }
      if (remove) {
        if (current != null) tx.delete(doc);
        return;
      }
      if (current == null) {
        if (revision != 0) throw const ChangeRejected();
        tx.set(doc, {
          'box': box,
          'revision': 0,
          'sentAt': FieldValue.serverTimestamp(),
        });
        return;
      }
      if (current['revision'] == revision) {
        final old = await cipher!.openNote(id, revision, current['box']);
        if (old['text'] == action['text'] && old['reply'] == action['reply']) {
          return;
        }
      }
      if (current['revision'] != revision - 1) throw const ChangeRejected();
      tx.update(doc, {'box': box, 'revision': revision});
    });
  }
}

final savedCardProvider = FutureProvider.autoDispose
    .family<LinkContent?, SavedCardKey>((ref, key) async {
      final cache = ref.watch(offlineProvider);
      if (cache == null) return null;
      final id = savedCoverId(key);
      ref.watch(savedCoverArrivalProvider(id));
      final service = ref.watch(photoSyncProvider)?.covers;
      final card = await cache.readNoteCard(key.owner, key.id);
      if (card != null &&
          card['revision'] == key.revision &&
          card['image'] != null) {
        return LinkContent.fromPreview(card['text'], card, saved: true);
      }
      if (service != null) {
        final packet = await cache.disk.read('link-$id');
        if (packet != null) return service.restore(key, packet);
      }
      if (card == null || card['revision'] != key.revision) return null;
      return LinkContent.fromPreview(card['text'], card, saved: true);
    });

typedef NotesQuery = ({int owner, int limit});
NotesQuery recentNotes(int owner) => (owner: owner, limit: historyPageSize);

SavedStore? _connected(Ref ref, int owner) {
  final connected = ref.watch(
    directChatProvider.select(
      (s) => s.number == owner && s.connection == Connection.online,
    ),
  );
  return connected ? ref.watch(savedStoreProvider) : null;
}

final _remoteProfile = StreamProvider.autoDispose.family<Json, int>((
  ref,
  owner,
) {
  final api = _connected(ref, owner);
  if (api == null) return const Stream.empty();
  final cache = ref.watch(offlineProvider);
  return api.profile(owner).map((value) {
    if (cache?.initial?.number == owner) {
      cache?.remember(owner, 'savedProfile', value);
    }
    return value;
  });
});

final savedProfileProvider = Provider.autoDispose.family<Json, int>((
  ref,
  owner,
) {
  final cache = ref.watch(offlineProvider);
  final local = cache?.initial?.number == owner
      ? cache?.extra['savedProfile'] as Json?
      : null;
  ref.watch(languageProvider);
  final data = <String, dynamic>{
    ...?(ref.watch(_remoteProfile(owner)).value ?? local),
  };
  for (final action in ref.watch(deferredProvider(owner))) {
    if (action['kind'] == 'savedProfile') data[action['id']] = action['value'];
  }
  if ((data['name'] as String? ?? '').trim().isEmpty) {
    data['name'] = strings.savedMessages;
  }
  return data;
});

final savedHistoryProvider = StreamProvider.autoDispose
    .family<List<Json>, NotesQuery>((ref, q) {
      final api = _connected(ref, q.owner);
      if (api == null) return const Stream.empty();
      final cache = ref.watch(offlineProvider);
      return api.notes(q.owner, q.limit).map((rows) {
        if (ref.mounted) {
          unawaited(ref.read(photoSyncProvider)?.offerSavedCards(rows));
        }
        if (cache?.initial?.number == q.owner && q.limit == historyPageSize) {
          cache?.remember(
            q.owner,
            'savedNotes',
            rows.take(historyPageSize).toList(),
          );
        }
        return rows;
      });
    });

List<Json> overlayNotes(List<Json> rows, List<Json> actions) {
  final notes = <String, Json>{for (final row in rows) row['id']: row};
  for (final action in actions) {
    if (action['kind'] != 'note') continue;
    final id = action['id'] as String;
    if (action['remove'] == true) {
      notes.remove(id);
    } else {
      notes[id] = {...action, 'pending': true};
    }
  }
  return notes.values.toList()
    ..sort((a, b) => (b['time'] as int).compareTo(a['time']));
}

final savedNotesProvider = Provider.autoDispose.family<List<Json>, NotesQuery>((
  ref,
  q,
) {
  final cache = ref.watch(offlineProvider);
  final local = cache?.initial?.number == q.owner
      ? (cache?.extra['savedNotes'] as List?)?.cast<Json>()
      : null;
  final rows =
      ref.watch(savedHistoryProvider(q)).value ??
      (q.limit > historyPageSize
          ? ref.watch(savedHistoryProvider(recentNotes(q.owner))).value
          : null) ??
      local ??
      const <Json>[];
  return overlayNotes(rows, ref.watch(deferredProvider(q.owner)));
});
