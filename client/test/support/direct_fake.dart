import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kitchentable/room_transport.dart';

class DirectFake implements DirectTransport {
  final votes = <(String, String?, int)>[];
  @override
  Future<void> react(String id, int vote, {String? group}) async {
    votes.add((id, group, vote));
  }

  @override
  Future<Message?> reread(String documentId) async =>
      rows.where((m) => m.messageKey == documentId).firstOrNull;
  @override
  Stream<ReceiptProgress> watchReceipts(int owner, int peer) =>
      Stream.value(const ReceiptProgress());
  final confirmations = <(int, ReceiptKind)>[];
  @override
  Future<void> acknowledge(Message message, ReceiptKind kind) async {
    confirmations.add((message.id, kind));
  }

  @override
  Stream<MessageRemovals> watchRemovals(int owner) => const Stream.empty();
  final deleted = <(String, String?)>[];
  @override
  Future<void> deleteMessage(String id, {String? group}) async {
    deleted.add((id, group));
    if (group == null) {
      rows.removeWhere((m) => m.id.toString() == id && m.sender == 100001);
    }
  }

  final rows = <Message>[];
  late VoidCallback changed;
  final recipients = <int>[];
  final peers = <int>[];
  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async {
    changed = onMessage;
  }

  @override
  Future<int> myNumber() async => 100001;
  @override
  Future<ContactDirectory> contacts() async =>
      (peers: List.of(peers), groupNames: Map.of(groupNames));
  final groupNames = <int, String>{};
  @override
  Future<String> createInvite() async => 'a' * 64;
  final numberRequests = <int>[];
  final sharedProfiles = <String>[];
  @override
  Future<void> shareContactProfile(String name) async {
    sharedProfiles.add(name);
  }

  @override
  Future<void> decideApproval(String id, bool approve) async =>
      throw UnsupportedError('Admin only');

  @override
  Future<ContactApproval> requestNumberApproval(int peer) async {
    numberRequests.add(peer);
    return ContactApproval(
      'b' * 64,
      peer,
      'pending',
      DateTime.now().add(const Duration(hours: 24)),
    );
  }

  @override
  Future<ContactApproval> requestApproval(String token) async =>
      ContactApproval(
        token,
        100002,
        'pending',
        DateTime.now().add(const Duration(hours: 24)),
      );
  @override
  Stream<ContactApproval?> watchApproval(int owner) => Stream.value(null);

  final hidden = <String, int>{};
  List<String> pins = [];
  @override
  Stream<List<String>> watchPins(int owner) async* {
    yield List.of(pins);
    await for (final _ in _visibility.stream) {
      yield List.of(pins);
    }
  }

  @override
  Future<void> changePin(PinChange change) async {
    if (change.pinned && hidden.containsKey(change.key)) return;
    pins = change.apply(pins);
    _visibility.add(null);
  }
  final legacyHidden = <int>[];
  final _visibility = StreamController<void>.broadcast();

  @override
  Stream<List<int>> legacyHiddenContacts(int owner) async* {
    yield List.of(legacyHidden);
    await for (final _ in _visibility.stream) {
      yield List.of(legacyHidden);
    }
  }

  @override
  Future<void> restoreLegacyContact(int peer) async {
    if (legacyHidden.remove(peer)) peers.add(peer);
    _visibility.add(null);
    changed();
  }

  @override
  Stream<Map<String, int>> hiddenChats(int owner) async* {
    yield Map.of(hidden);
    await for (final _ in _visibility.stream) {
      yield Map.of(hidden);
    }
  }

  @override
  Future<void> hideChat(String key) async {
    pins.remove(key);
    hidden[key] = DateTime.now().microsecondsSinceEpoch;
    _visibility.add(null);
  }

  @override
  Future<void> restoreChat(String key, int hiddenAt) async {
    if (hidden[key] == hiddenAt) {
      hidden.remove(key);
      _visibility.add(null);
    }
  }

  @override
  Future<List<Message>> history(int after) async =>
      rows.where((m) => m.id > after).toList();
  @override
  Future<int> sendTo(
    int number,
    String token,
    String text, {
    String? replyTo,
  }) async {
    recipients.add(number);
    rows.add(
      Message(
        rows.length + 1,
        100001,
        text,
        DateTime(2026),
        recipient: number,
        token: token,
        replyTo: replyTo,
      ),
    );
    changed();
    return rows.last.id;
  }

  @override
  Future<void> close() async {}
}
