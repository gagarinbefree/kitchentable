import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat.dart';
import 'groups.dart';
import 'links.dart';
import 'message_edit.dart';
import 'offline.dart';
import 'room_transport.dart';
import 'saved_notes.dart';

final deferredProvider = NotifierProvider.family<Deferred, List<Json>, int>(
  Deferred.new,
);

extension LocalChanges on List<Json> {
  Json? lookup(String kind, String id, [String? group]) =>
      where((e) => e['kind'] == kind && e['id'] == id && e['group'] == group)
          .lastOrNull;
  Message? applyDirect(Message message) {
    if (isEmpty) return message;
    if (lookup('delete', message.id.toString()) != null) return null;
    final edit = lookup('edit', message.messageKey);
    if (edit == null) return message;
    return decodeMessage({
      ...encodeMessage(message),
      'text': edit['text'],
      'link': null,
    });
  }

  GroupPost? applyPost(GroupPost post, String group) {
    if (isEmpty) return post;
    if (lookup('delete', post.id, group) != null) return null;
    final edit = lookup('edit', post.id, group);
    if (edit == null) return post;
    return decodePost({
      ...encodePost(post),
      'body': edit['text'],
      'bodyEn': null,
      'link': null,
    });
  }
}

PinChange queuedPin(Json row) =>
    PinChange(row['id'], row['pinned'], before: row['before']);

// A durable journal of absolute operations, never "toggle" or "increment".
// Replace a pending vote/read cursor, but keep the original revision for edits.
class Deferred extends Notifier<List<Json>> {
  Deferred(this.owner);
  final int owner;
  bool _busy = false;
  Future<void> _tail = Future.value();
  Timer? _timer;
  @override
  List<Json> build() {
    final store = ref.read(offlineProvider);
    ref.onDispose(() => _timer?.cancel());
    ref.listen(directChatProvider.select((s) => (s.number, s.connection)), (
      _,
      next,
    ) {
      if (next == (owner, Connection.online)) scheduleMicrotask(_drain);
    });
    scheduleMicrotask(_drain);
    return store?.pending.where((e) => e['owner'] == owner).toList() ?? [];
  }

  bool get online {
    if (!ref.mounted) return false;
    final chat = ref.read(directChatProvider);
    return chat.connection == Connection.online && chat.number == owner;
  }

  Future<void> _mutate(List<Json> Function(List<Json>) apply) {
    final work = _tail.then((_) async {
      if (!ref.mounted || ref.read(directChatProvider).number != owner) return;
      final next = apply(state);
      if (identical(next, state)) return;
      await ref.read(offlineProvider)?.saveActions(owner, next);
      if (ref.mounted) state = next;
    });
    _tail = work.catchError((Object _) {});
    return work;
  }

  Future<void> _enqueue(
    String kind,
    String id,
    String? group,
    Json fields,
  ) async {
    await _mutate((items) {
      // A later move may depend on the position set by an earlier move.
      final old = kind == 'pin' || kind == 'note'
          ? null
          : items.lookup(kind, id, group);
      if (kind == 'read' &&
          old != null &&
          old['message']['id'] >= fields['message']['id']) {
        return items;
      }
      return [
        for (final e in items)
          if (!identical(e, old) &&
              !(kind == 'delete' &&
                  e['kind'] == 'edit' &&
                  e['group'] == group &&
                  e['id'] == id))
            e,
        {'owner': owner, 'kind': kind, 'id': id, 'group': group, ...fields},
      ];
    });
    unawaited(_drain());
  }

  Future<void> note(String id, Json fields) =>
      _enqueue('note', id, null, fields);
  Future<void> savedProfile(String field, String value) =>
      _enqueue('savedProfile', field, null, {'value': value});
  Future<void> react(String id, int vote, {String? group}) =>
      _enqueue('vote', id, group, {'vote': vote});
  Future<void> pin(PinChange change) => _enqueue('pin', change.key, null, {
    'pinned': change.pinned,
    'before': change.before,
  });
  Future<void> delete(String id, {String? group}) =>
      _enqueue('delete', id, group, {});
  Future<void> read(Message m) => _enqueue('read', m.sender.toString(), null, {
    'message': encodeMessage(m),
  });
  Future<void> groupRead(GroupSession s, GroupPost post) => _enqueue(
    'groupRead',
    s.id,
    s.id,
    {'session': encodeSession(s), 'post': encodePost(post)},
  );
  Future<void> edit(EditTarget t, String text, LinkContent? link) =>
      _enqueue('edit', t.id, t.group, {
        'peer': t.peer,
        'text': text,
        'revision': t.revision,
        'encrypted': t.encrypted,
        'reply': t.replyTo,
        'seconds': t.sentAt?.seconds,
        'nanos': t.sentAt?.nanoseconds,
        'link': link == null ? null : base64Encode(link.encode()),
      });

  Future<void> _send(Json action) async {
    final api = ref.read(directTransportProvider);
    final id = action['id'] as String;
    final group = action['group'] as String?;
    switch (action['kind']) {
      case 'savedProfile':
      case 'note':
        final store = ref.read(savedStoreProvider);
        if (store == null) throw const FormatException('Disconnected');
        await store.save(owner, action);
      case 'pin':
        await api.changePin(queuedPin(action));
      case 'vote':
        await api.react(id, action['vote'], group: group);
      case 'delete':
        await ref
            .read(directChatProvider.notifier)
            .deleteMessage(id, group: group);
      case 'read':
        await api.acknowledge(
          decodeMessage(action['message']),
          ReceiptKind.read,
        );
      case 'groupRead':
        final groups = ref.read(groupStoreProvider);
        if (groups == null) throw const FormatException('Disconnected');
        await groups.markRead(
          decodeSession(action['session']),
          decodePost(action['post']),
        );
      case 'edit':
        final link = action['link'] as String?;
        await ref.read(saveEditProvider)(
          EditTarget.restore(action),
          action['text'],
          link == null ? null : LinkContent.decode(base64Decode(link)),
        );
    }
  }

  Future<void> _drain() async {
    if (!online || _busy || state.isEmpty) return;
    _timer?.cancel();
    _busy = true;
    final tried = <Json>{};
    var pinsBlocked = false;
    final blockedNotes = <String>{};
    try {
      while (online) {
        final item = state
            .where(
              (e) =>
                  !tried.contains(e) &&
                  !(pinsBlocked && e['kind'] == 'pin') &&
                  !(e['kind'] == 'note' && blockedNotes.contains(e['id'])),
            )
            .firstOrNull;
        if (item == null) break;
        tried.add(item);
        try {
          await _send(item);
        } catch (error) {
          if (!online) break;
          if (error is! EditConflict &&
              error is! ChangeRejected &&
              !(error is FirebaseException &&
                  const {
                    'not-found',
                    'permission-denied',
                    'invalid-argument',
                  }.contains(error.code))) {
            if (item['kind'] == 'pin') pinsBlocked = true;
            if (item['kind'] == 'note') blockedNotes.add(item['id']);
            continue;
          }
          if (item['kind'] != 'read' && item['kind'] != 'groupRead') {
            ref.read(deferredFailureProvider.notifier).report();
          }
        }
        if (!online) break;
        await _mutate(
          (items) => items.contains(item) ? ([...items]..remove(item)) : items,
        );
      }
    } catch (_) {
      // A failed journal write leaves the action available for a retry.
    } finally {
      _busy = false;
      if (online && state.isNotEmpty) {
        _timer = Timer(const Duration(seconds: 10), _drain);
      }
    }
  }
}

class DeferredFailure extends Notifier<int> {
  @override
  int build() => 0;
  void report() => state++;
}

final deferredFailureProvider = NotifierProvider<DeferredFailure, int>(
  DeferredFailure.new,
);
