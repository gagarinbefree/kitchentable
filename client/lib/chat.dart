import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'room_transport.dart';
import 'firebase_transport.dart';
import 'unread.dart';
import 'message_receipts.dart';

final credentialProvider = Provider<String>(
  (ref) => throw StateError('Missing device credential'),
);
final directTransportProvider = Provider<DirectTransport>(
  (ref) => FirebaseDirect(ref.watch(credentialProvider)),
);
final directChatProvider = NotifierProvider<DirectChat, ChatState>(
  DirectChat.new,
);

final messageReceiptsProvider = StreamProvider.autoDispose
    .family<ReceiptProgress, int>((ref, peer) {
      final owner = ref.watch(directChatProvider.select((s) => s.number));
      if (owner == null) return const Stream.empty();
      return ref.watch(directTransportProvider).watchReceipts(owner, peer);
    });

enum Connection { connecting, online, offline, unconfigured, banned }

class ChatState {
  const ChatState(
    this.messages,
    this.connection, [
    this.number,
    this.contacts = const [],
    this.outbox = const [],
    this.groupNames = const {},
    this.removals = const MessageRemovals(),
  ]);
  final MessageRemovals removals;
  final List<Message> outbox;
  final List<int> contacts;
  final Map<int, String> groupNames;

  ChatState withOutbox(List<Message> items) => ChatState(
    messages,
    connection,
    number,
    contacts,
    items,
    groupNames,
    removals,
  );
  final int? number;
  final List<Message> messages;
  final Connection connection;
}

class DirectChat extends Notifier<ChatState> {
  late DirectTransport _transport;
  late ReceiptWriter _receipts;
  Timer? _retry;
  StreamSubscription<MessageRemovals>? _removals;
  int _lastFetched = 0;
  int _session = 0;
  bool _ready = false;
  Completer<void>? _reading;
  bool _dirty = false;

  @override
  ChatState build() {
    _transport = ref.watch(directTransportProvider);
    _receipts = ReceiptWriter(_transport.acknowledge);
    ref.onDispose(_receipts.dispose);
    if (_transport is FirebaseDirect && !FirebaseDirect.configured) {
      return const ChatState([], Connection.unconfigured);
    }
    _retry = Timer(Duration.zero, _connect);
    ref.onDispose(() {
      _session++;
      _retry?.cancel();
      _removals?.cancel();
      unawaited(_transport.close());
    });
    return const ChatState([], Connection.connecting);
  }

  bool _current(int session) => ref.mounted && session == _session;

  Future<void> _connect() async {
    final session = ++_session;
    try {
      await _transport.connect(
        () => _refresh(session),
        () => _disconnect(session),
      );
      if (!_current(session)) return;
      final number = await _transport.myNumber();
      if (!_current(session)) return;
      state = ChatState(
        state.messages,
        state.connection,
        number,
        state.contacts,
        state.outbox,
        state.groupNames,
        state.removals,
      );
      _removals = _transport.watchRemovals(number).listen((changes) {
        if (_current(session)) _applyRemovals(changes);
      }, onError: (Object _) => _disconnect(session));
      _ready = true;
      await _refresh(session);
    } on SubscriberBanned {
      _disconnect(session, banned: true);
    } on Exception {
      _disconnect(session);
    }
  }

  void retryAccess() {
    if (state.connection != Connection.banned || _retry?.isActive != true) {
      return;
    }
    _retry?.cancel();
    unawaited(_connect());
  }

  void _disconnect(int session, {bool banned = false}) {
    if (!_current(session)) return;
    _session++;
    _ready = false;
    _reading = null;
    _dirty = false;
    banned = banned || state.connection == Connection.banned;
    if (banned) _lastFetched = 0;
    state = banned
        ? const ChatState([], Connection.banned)
        : ChatState(
            state.messages,
            Connection.offline,
            state.number,
            state.contacts,
            state.outbox,
            state.groupNames,
            state.removals,
          );
    _removals?.cancel();
    unawaited(_transport.close());
    _retry = Timer(Duration(seconds: banned ? 60 : 2), _connect);
  }

  Future<void> _refresh(int session) async {
    if (!_current(session)) return;
    _dirty = true;
    if (!_ready) return;
    // A caller waiting for a refresh must also see the follow-up page when
    // another notification arrives while history or edits are being read.
    final pending = _reading;
    if (pending != null) return pending.future;
    final cycle = _reading = Completer<void>();
    try {
      do {
        _dirty = false;
        final page = await _transport.history(_lastFetched);
        if (!_current(session)) return;
        final directory = await _transport.contacts();
        final contacts = directory.peers;
        if (!_current(session)) return;
        if (page.isNotEmpty) _lastFetched = page.last.id;
        final removed = state.removals.direct;
        if (page.isNotEmpty ||
            state.connection != Connection.online ||
            !listEquals(state.contacts, contacts) ||
            !mapEquals(state.groupNames, directory.groupNames)) {
          final saved = {
            for (final m in page)
              if (m.sender == state.number) m.token,
          };
          for (final m in page) {
            if (m.review == null &&
                !removed.contains(m.id) &&
                m.recipient == state.number) {
              _receipts.advance(m, ReceiptKind.delivered);
            }
          }
          state = ChatState(
            [...state.messages, ...page.where((m) => !removed.contains(m.id))],
            Connection.online,
            state.number,
            contacts,
            state.outbox.where((m) => !saved.contains(m.token)).toList(),
            directory.groupNames,
            state.removals,
          );
        }
        if (page.length == 200) {
          _dirty = true;
        } else {
          if (state.removals.edits.isNotEmpty) await _syncEdits(session);
          if (!_current(session)) return;
          ref
              .read(unreadProvider)
              .receive(state.messages, state.number!, contacts.toSet());
        }
      } while (_dirty);
    } on Exception {
      _disconnect(session);
    } finally {
      if (identical(_reading, cycle)) _reading = null;
      cycle.complete();
    }
  }

  Future<void> _syncEdits(int session) async {
    final changes = state.removals.edits;
    if (changes.isEmpty) return;
    final updates = <int, Message>{};
    for (final m in state.messages) {
      if ((changes[m.id] ?? 0) <= m.revision) continue;
      final fresh = await _transport.reread(m.messageKey);
      if (!_current(session)) return;
      if (fresh != null && fresh.id == m.id && fresh.revision > m.revision) {
        updates[m.id] = fresh;
      }
    }
    if (updates.isEmpty) return;
    state = ChatState(
      [for (final m in state.messages) updates[m.id] ?? m],
      state.connection,
      state.number,
      state.contacts,
      state.outbox,
      state.groupNames,
      state.removals,
    );
  }

  void _applyRemovals(MessageRemovals changes) {
    final editsChanged = !mapEquals(changes.edits, state.removals.edits);
    final removed = changes.direct;
    state = ChatState(
      state.messages.where((m) => !removed.contains(m.id)).toList(),
      state.connection,
      state.number,
      state.contacts,
      state.outbox.where((m) => !removed.contains(m.id)).toList(),
      state.groupNames,
      changes,
    );
    if (_reading == null && state.connection == Connection.online) {
      ref
          .read(unreadProvider)
          .receive(state.messages, state.number!, state.contacts.toSet());
    }
    if (editsChanged && changes.edits.isNotEmpty) unawaited(refreshInbox());
  }

  Future<void> deleteMessage(String id, {String? group}) async {
    if (!_ready) throw const FormatException('Disconnected');
    await _transport.deleteMessage(id, group: group);
    if (!ref.mounted || group != null) return;
    final previous = state.removals;
    _applyRemovals(
      MessageRemovals(
        direct: {...previous.direct, int.parse(id)},
        photos: previous.photos,
        groups: previous.groups,
        edits: previous.edits,
        reactions: previous.reactions,
      ),
    );
  }

  Future<void> refreshInbox() => _refresh(_session);
  Future<String> createInvite() => _transport.createInvite();
  Future<ContactApproval> requestApproval(String token) =>
      _transport.requestApproval(token);

  Future<void> hideContact(int peer) async {
    if (peer == administratorNumber) return;
    if (!_ready) throw const FormatException('Disconnected');
    await _transport.hideContact(peer);
    await refreshInbox();
  }

  void markRead(Message message) {
    if (message.recipient == state.number) {
      _receipts.advance(message, ReceiptKind.read);
    }
  }

  Future<void> sendTo(
    int number,
    String text,
    String token, {
    String? replyTo,
  }) async {
    if (!_ready) throw const FormatException('Disconnected');
    final session = _session;
    final owner = state.number!;
    if (!state.messages.any((m) => m.sender == owner && m.token == token) &&
        !state.outbox.any((m) => m.token == token)) {
      state = state.withOutbox([
        ...state.outbox,
        Message(
          0,
          owner,
          text,
          DateTime.now(),
          recipient: number,
          token: token,
          replyTo: replyTo,
        ),
      ]);
    }
    try {
      final id = await _transport.sendTo(number, token, text, replyTo: replyTo);
      if (!ref.mounted) return;
      if (state.outbox.any((m) => m.token == token)) {
        state = state.withOutbox([
          for (final m in state.outbox)
            if (m.token == token)
              Message(
                id,
                owner,
                text,
                m.time,
                recipient: number,
                token: token,
                replyTo: replyTo,
              )
            else
              m,
        ]);
      }
      unawaited(_refresh(session));
    } on Exception {
      if (ref.mounted) {
        state = state.withOutbox(
          state.outbox.where((m) => m.token != token).toList(),
        );
      }
      rethrow;
    }
  }
}
