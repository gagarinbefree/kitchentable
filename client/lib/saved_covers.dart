import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'links.dart';
import 'message_cipher.dart';
import 'offline.dart';
import 'secure_messages.dart';

typedef SavedCardKey = ({int owner, String id, int revision});

// Same 16 bytes, in network order, as PhotoRecords.CoverId. This lets a
// device find the cover even when the note predates cover synchronization.
String savedCoverId(SavedCardKey key) {
  final (:owner, :id, :revision) = key;
  final h = sha256
      .convert(utf8.encode('saved-cover/v1/$owner/$id/$revision'))
      .toString();
  return [
    h.substring(0, 8),
    h.substring(8, 12),
    h.substring(12, 16),
    h.substring(16, 20),
    h.substring(20, 32),
  ].join('-');
}

final savedCoverArrivalProvider = Provider.autoDispose.family<Object, String>(
  (ref, id) => Object(),
);

class SavedCovers {
  SavedCovers(this.cache, this.messages);
  final OfflineStore cache;
  final Future<SecureMessages> Function() messages;

  MessageHeader _header(SavedCardKey key, SecureMessages secure) {
    final owner = key.owner;
    if (secure.cipher.number != owner) {
      throw const FormatException('Wrong account');
    }
    return MessageHeader.group(
      sender: owner,
      groupId: 'saved/$owner',
      id: 'cover/${savedCoverId(key)}',
    );
  }

  Future<Uint8List> seal(SavedCardKey key, LinkContent card) async {
    final secure = await messages();
    final packet = await sealLink(card, secure, _header(key, secure), const {});
    if (packet['cipher'] is! String) {
      throw const FormatException('Missing cover key');
    }
    final bytes = utf8.encode(jsonEncode(packet));
    if (bytes.length > maxLinkPacketSize) {
      throw const FormatException('Oversized cover');
    }
    return bytes;
  }

  Future<LinkContent> open(SavedCardKey key, Uint8List bytes) async {
    if (bytes.length > maxLinkPacketSize) {
      throw const FormatException('Oversized cover');
    }
    final packet = jsonDecode(utf8.decode(bytes));
    if (packet is! Json ||
        packet['cipher'] is! String ||
        packet['audience'] is! List ||
        (packet['audience'] as List).isNotEmpty) {
      throw const FormatException('Invalid saved cover');
    }
    final secure = await messages();
    final card = await openLink(
      packet,
      secure,
      _header(key, secure),
      saved: true,
    );
    if (!card.preview || card.image == null) {
      throw const FormatException('Missing image');
    }
    return card;
  }

  Future<LinkContent> restore(SavedCardKey key, Uint8List bytes) async {
    final card = await open(key, bytes);
    final current = await cache.readNoteCard(key.owner, key.id);
    if ((current?['revision'] as int? ?? -1) <= key.revision) {
      await cache.writeNoteCard(key.owner, key.id, {
        ...card.toJson(),
        'revision': key.revision,
      });
    }
    return card;
  }
}
