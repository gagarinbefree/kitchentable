import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'chat.dart';
import 'firebase_transport.dart';
import 'groups.dart';
import 'links.dart';
import 'message_cipher.dart';
import 'outbox.dart';
import 'photo_storage.dart';
import 'photo_transfer.dart';
import 'room_transport.dart';
import 'secure_messages.dart';

sealed class ComposerTarget {
  String get text;
  String? get linkId;
  void close() {}
}

class QueuedEdit extends ComposerTarget {
  QueuedEdit(this.queue, this.job);
  final Outbox queue;
  final QueuedMessage job;
  @override
  String get text => job.body;
  @override
  String? get linkId => job.link ? job.localId : null;
  @override
  void close() => queue.endEdit(job);
}

class EditTarget extends ComposerTarget {
  EditTarget.restore(Map<String, dynamic> data)
    : id = data['id'],
      peer = data['peer'],
      group = data['group'],
      sender = data['owner'],
      revision = data['revision'],
      encrypted = data['encrypted'],
      replyTo = data['reply'],
      sentAt = data['seconds'] == null
          ? null
          : Timestamp(data['seconds'], data['nanos']),
      text = data['text'],
      linkId = null;

  EditTarget.direct(Message message)
    : id = message.messageKey,
      peer = message.recipient,
      group = null,
      sentAt = null,
      replyTo = message.replyTo,
      sender = message.sender,
      revision = message.revision,
      encrypted = message.encrypted,
      linkId = message.linkId,
      text = message.text;

  EditTarget.groupPost(String groupId, GroupPost post)
    : id = post.id,
      peer = null,
      group = groupId,
      sentAt = post.sentAt!,
      replyTo = post.replyTo,
      sender = post.sender,
      revision = post.revision,
      encrypted = post.encrypted,
      linkId = post.linkId,
      text = post.body;

  final String id;
  @override
  final String text;
  final int sender, revision;
  final int? peer;
  final String? group, replyTo;
  @override
  final String? linkId;
  final Timestamp? sentAt;
  final bool encrypted;

  MessageHeader header(String key) => group == null
      ? MessageHeader.direct(
          sender: sender,
          recipient: peer!,
          id: key,
          replyTo: replyTo,
        )
      : MessageHeader.group(
          sender: sender,
          groupId: group!,
          id: key,
          replyTo: replyTo,
        );

  Future<Map<String, dynamic>> encode(
    SecureMessages? secure,
    Set<int> peers,
    String value,
    LinkContent? link,
    String? newId,
  ) async {
    if (value.isEmpty || value.length > 2000) {
      throw const FormatException('Invalid message');
    }
    final fields = <String, dynamic>{
      'id': id,
      'group': ?group,
      'revision': revision,
    };
    if (link != null) {
      final packet = await sealLink(link, secure, header('link/$newId'), peers);
      if (encrypted && packet['cipher'] == null) {
        throw MissingMessagingKey(sender);
      }
      return {...fields, 'linkId': newId!, 'link': packet};
    }
    final payload = await secure.forSend(header(id), value, peers);
    if (encrypted && payload['cipher'] == null) {
      throw MissingMessagingKey(sender);
    }
    return {
      ...fields,
      if (payload['cipher'] != null)
        'cipher': payload['cipher']
      else
        'body': value,
    };
  }
}

class EditConflict implements Exception {
  const EditConflict();
}

typedef SaveEdit = Future<void> Function(EditTarget, String, LinkContent?);

final saveEditProvider = Provider<SaveEdit>((ref) {
  final api = ref.watch(directTransportProvider);
  final disk = ref.watch(photoStorageProvider);
  return (target, text, link) async {
    if (api is! FirebaseDirect || api.number != target.sender) {
      throw const EditConflict();
    }
    await _save(api, disk, target, text, link);
  };
});

Future<void> _save(
  FirebaseDirect api,
  PhotoStorage disk,
  EditTarget target,
  String text,
  LinkContent? link,
) async {
  final peers = <int>{};
  if (target.group == null) {
    peers.add(target.peer!);
  } else {
    final roster = await api.database
        .collection('groups/${target.group}/groupMembers')
        .where('state', isEqualTo: 'active')
        .get(const GetOptions(source: Source.server));
    for (final doc in roster.docs) {
      final member = doc.data();
      if ((member['joinedAt'] as Timestamp).compareTo(target.sentAt!) <= 0) {
        peers.add(member['number'] as int);
      }
    }
    if (!peers.remove(target.sender)) throw const EditConflict();
  }

  final newId = link == null ? null : const Uuid().v4();
  final payload = await target.encode(
    await api.encryption.forSending(),
    peers,
    text,
    link,
    newId,
  );
  final headers = {
    ...await api.apiHeaders(),
    'Content-Type': 'application/json',
  };
  // The originating device isn't in the delivery queue. Persist its copy first.
  if (link != null) await disk.write('link-$newId', link.encode());
  final response = await http
      .post(
        Uri.parse('$chatServer/messages/edit'),
        headers: headers,
        body: utf8.encode(jsonEncode(payload)),
      )
      .timeout(const Duration(seconds: 35));
  if (response.statusCode == 204) return;
  if (newId != null &&
      response.statusCode >= 400 &&
      response.statusCode < 500) {
    await disk.remove('link-$newId');
  }
  if (const {403, 404, 409}.contains(response.statusCode)) {
    throw const EditConflict();
  }
  throw const FormatException('Edit failed');
}
