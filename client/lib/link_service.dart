import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'localization.dart';
import 'chat.dart';
import 'firebase_transport.dart';
import 'links.dart';
import 'message_cipher.dart';
import 'photo_storage.dart';
import 'room_transport.dart';

final linkServiceProvider = Provider<LinkService?>((ref) {
  final api = ref.watch(directTransportProvider);
  return api is FirebaseDirect ? LinkService(api) : null;
});

MessageHeader _header(
  String id,
  int sender,
  int? peer,
  String? group,
  String? replyTo,
) => group == null
    ? MessageHeader.direct(
        sender: sender,
        recipient: peer!,
        id: 'link/$id',
        replyTo: replyTo,
      )
    : MessageHeader.group(
        sender: sender,
        groupId: group,
        id: 'link/$id',
        replyTo: replyTo,
      );

class LinkService {
  LinkService(this.api);
  final FirebaseDirect api;

  Future<Map<String, dynamic>> preview(Uri uri, {bool choices = false}) async {
    final result = await http
        .post(
          Uri.parse('$chatServer/links/preview').replace(
            queryParameters: {
              'coverKiB': (maxLinkCoverSize ~/ 1024).toString(),
              if (choices) 'choices': '1',
            },
          ),
          headers: await api.apiHeaders(),
          body: utf8.encode(previewAddress(uri).toString()),
        )
        .timeout(Duration(seconds: choices || isTildaPage(uri) ? 12 : 6));
    if (result.statusCode != 200) return {};
    return jsonDecode(utf8.decode(result.bodyBytes)) as Map<String, dynamic>;
  }

  Future<LinkContent> receive(
    String id,
    Uint8List bytes,
    Map<String, dynamic> meta,
  ) async {
    final packet = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final group = meta['group'] as String;
    final header = _header(
      id,
      meta['sender'] as int,
      meta['peer'] as int,
      group.isEmpty ? null : group,
      meta['replyTo'] as String?,
    );
    return openLink(
      packet,
      packet.containsKey('cipher') ? await api.encryption.messages : null,
      header,
    );
  }

  Future<PreparedLink> prepare(
    LinkContent content, {
    required String id,
    Uint8List? packetBytes,
    int? peer,
    String? group,
    String? replyTo,
  }) async {
    final path = Uri.parse('$chatServer/links/$id').replace(
      queryParameters: {
        if (peer != null) 'peer': '$peer',
        'group': ?group,
        'replyTo': ?replyTo,
      },
    );
    if (packetBytes != null) {
      return PreparedLink(id, path, packetBytes, content);
    }
    final sender = api.number;
    final peers = <int>{};
    if (group == null) {
      peers.add(peer!);
    } else {
      final members = await api.database
          .collection('groups/$group/groupMembers')
          .where('state', isEqualTo: 'active')
          .get(const GetOptions(source: Source.server));
      peers.addAll(members.docs.map((m) => m.data()['number'] as int));
      if (!peers.remove(sender)) {
        throw FormatException(strings.groupUnavailable);
      }
    }
    final packet = await sealLink(
      content,
      await api.encryption.forSending(),
      _header(id, sender, peer, group, replyTo),
      peers,
    );
    return PreparedLink(id, path, utf8.encode(jsonEncode(packet)), content);
  }

  Future<void> publish(PreparedLink link, PhotoStorage disk) async {
    await disk.write('link-${link.id}', link.content.encode());
    final response = await http
        .post(
          link.path,
          headers: {
            ...await api.apiHeaders(),
            'Content-Type': 'application/json',
          },
          body: link.bytes,
        )
        .timeout(const Duration(seconds: 35));
    if (response.statusCode != 204) {
      if (const {400, 403, 409, 413}.contains(response.statusCode)) {
        throw const LinkConflict();
      }
      throw http.ClientException('Link upload failed');
    }
  }
}

class LinkConflict implements Exception {
  const LinkConflict();
}

class PreparedLink {
  const PreparedLink(this.id, this.path, this.bytes, this.content);
  final String id;
  final Uri path;
  final Uint8List bytes;
  final LinkContent content;
}
