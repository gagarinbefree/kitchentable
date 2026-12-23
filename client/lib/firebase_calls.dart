import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';

class _AnsweredElsewhere implements Exception {
  const _AnsweredElsewhere();
}

class FirebaseCalls {
  FirebaseCalls(this.database, this.number, this.credentials, this.deviceId);
  final String deviceId;
  final String _attempt = const Uuid().v4();
  final FirebaseFirestore database;
  final int number;
  final Future<Map<String, dynamic>> Function() credentials;
  void Function(Map<String, dynamic>)? onVideo;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _slot;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _call;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _signals;
  Timer? _heartbeat;
  String? _id;
  String? _phase;
  int _nextIce = 0;
  String? _outgoing;
  bool _closed = false;
  bool _owns(String id) => _outgoing == id || _accepted.contains(id);
  final _seen = <String>{};
  final _accepted = <String>{};
  Future<void> _slotWork = Future.value();
  DocumentReference<Map<String, dynamic>> get _ownSlot =>
      database.collection('callSlots').doc('$number');
  DocumentReference<Map<String, dynamic>> _reference(String id) =>
      database.collection('calls').doc(id);

  void _background(Future<void> task) {
    unawaited(
      task.catchError((Object _) {
        onVideo?.call({'kind': 'offline'});
      }),
    );
  }

  void start() {
    _slot = _ownSlot.snapshots(includeMetadataChanges: true).listen((snapshot) {
      // Local slot writes precede server permission checks for the new call.
      if (snapshot.metadata.hasPendingWrites) return;
      if (snapshot.metadata.isFromCache) return;
      final id = snapshot.data()?['id'];
      _slotWork = _slotWork
          .then((_) async {
            if (_closed) return;
            if (id is String && id != _id) {
              await _watch(id);
            } else if (id == null && _id != null) {
              onVideo?.call({'id': _id, 'kind': 'ended'});
              await _unwatch();
            }
          })
          .catchError((Object _) {
            onVideo?.call({'kind': 'offline'});
          });
    }, onError: (Object _) => onVideo?.call({'kind': 'offline'}));
  }

  Future<void> _unwatch() async {
    _heartbeat?.cancel();
    final oldCall = _call;
    final oldSignals = _signals;
    _call = null;
    _signals = null;
    _id = null;
    _phase = null;
    _seen.clear();
    await oldCall?.cancel();
    await oldSignals?.cancel();
  }

  Future<void> _watch(String id) async {
    if (_id != null) onVideo?.call({'id': _id, 'kind': 'ended'});
    await _unwatch();
    if (_closed) return;
    _id = id;
    _nextIce = 0;
    _call = _reference(id).snapshots(includeMetadataChanges: true).listen((
      snapshot,
    ) {
      if (_closed || _id != id) return;
      if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
        return;
      }
      final data = snapshot.data();
      if (data == null || data['state'] == 'ended') {
        onVideo?.call({'id': id, 'kind': 'ended'});
        _background(_clearSlot(id));
        return;
      }
      final phase = data['state'] as String;
      if (phase == _phase) return;
      _phase = phase;
      final created = data['createdAt'];
      if (phase == 'ringing' &&
          created is Timestamp &&
          created
              .toDate()
              .add(const Duration(seconds: 45))
              .isBefore(DateTime.now())) {
        _background(_end(id));
      } else if (phase == 'ringing' && data['callee'] == number) {
        onVideo?.call({
          'id': id,
          'kind': 'ring',
          'peer': data['caller'],
          'voice': data['voice'] == true,
          if (created is Timestamp)
            'expiresAt': created
                .toDate()
                .add(const Duration(seconds: 45))
                .millisecondsSinceEpoch,
        });
      } else if (phase == 'accepted' &&
          (_outgoing == id ||
              (_accepted.contains(id) && data['answerAttempt'] == _attempt))) {
        onVideo?.call({'id': id, 'kind': 'accepted'});
      } else if (phase == 'accepted') {
        _accepted.remove(id);
        onVideo?.call({'id': id, 'kind': 'answeredElsewhere'});
      }
    }, onError: (Object _) => onVideo?.call({'kind': 'offline'}));
    _signals = _reference(id)
        .collection('signals')
        .orderBy('createdAt')
        .snapshots()
        .listen((snapshot) {
          if (_closed || _id != id || !_owns(id)) return;
          for (final document in snapshot.docs) {
            final data = document.data();
            if (data['sender'] != number && _seen.add(document.id)) {
              onVideo?.call({
                'id': id,
                'kind': data['kind'],
                'data': data['data'],
              });
            }
          }
        }, onError: (Object _) => onVideo?.call({'kind': 'offline'}));
    _heartbeat = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!_owns(id)) return;
      unawaited(
        _renew(id).catchError((Object _) {
          onVideo?.call({'kind': 'offline'});
        }),
      );
    });
  }

  Future<void> _renew(String id) => database.runTransaction((
    transaction,
  ) async {
    final slot = await transaction.get(_ownSlot);
    if (slot.data()?['id'] == id) {
      transaction.update(_ownSlot, {'updatedAt': FieldValue.serverTimestamp()});
    }
  });
  Future<void> _clearSlot(String id) async {
    await database.runTransaction((transaction) async {
      final slot = await transaction.get(_ownSlot);
      if (slot.data()?['id'] == id) transaction.delete(_ownSlot);
    });
    if (_id == id) await _unwatch();
    if (_outgoing == id) _outgoing = null;
    _accepted.remove(id);
  }

  Future<void> _end(String id, {bool decline = false}) async {
    final ended = await database.runTransaction((transaction) async {
      final reference = _reference(id);
      final data = (await transaction.get(reference)).data();
      if (data == null || data['state'] == 'ended') return true;
      if (data['state'] == 'accepted' &&
          (_outgoing != id &&
              (!_accepted.contains(id) || data['answerAttempt'] != _attempt))) {
        return false;
      }
      if (data['caller'] == number && _outgoing != id) return false;
      if (decline && (data['state'] != 'ringing' || data['callee'] != number)) {
        return false;
      }
      transaction.update(reference, {
        'state': 'ended',
        'endedAt': FieldValue.serverTimestamp(),
        if (decline) 'declined': true,
      });
      return true;
    });
    if (ended) await _clearSlot(id);
  }

  Future<Object?> video(String method, List<Object> args) async {
    if (method == 'VideoReady') {
      if (_closed || _outgoing != null || _id != null) return null;
      // A suspended browser can resume before the realtime stream reconnects.
      final slot = await _ownSlot
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 5));
      final id = slot.data()?['id'];
      if (id is String && !slot.metadata.hasPendingWrites) {
        await (_slotWork = _slotWork.then((_) async {
          if (!_closed && _outgoing == null && _id == null) await _watch(id);
        }));
      }
      return null;
    }
    final id = args.first as String;
    if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) {
      throw const FormatException('Invalid call');
    }
    if (method == 'VideoStart') {
      final peer = args[1] as int;
      if (peer <= 0 || peer == number) {
        throw const FormatException('Invalid peer');
      }
      final otherSlot = database.collection('callSlots').doc('$peer');
      _outgoing = id;
      try {
        await database.runTransaction((transaction) async {
          await transaction.get(_ownSlot);
          transaction.set(_reference(id), {
            'caller': number,
            'callerDevice': deviceId,
            'callee': peer,
            if (args[2] == true) 'voice': true,
            'state': 'ringing',
            'createdAt': FieldValue.serverTimestamp(),
          });
          transaction.set(_ownSlot, {
            'id': id,
            'peer': peer,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          transaction.set(otherSlot, {
            'id': id,
            'peer': number,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        });
      } on Object {
        _outgoing = null;
        rethrow;
      }
      return null;
    }
    if (method == 'VideoAccept') {
      _accepted.add(id);
      try {
        await database.runTransaction((transaction) async {
          final call = await transaction.get(_reference(id));
          final data = call.data();
          if (data?['state'] == 'accepted') {
            if (data?['answerAttempt'] == _attempt) return;
            throw const _AnsweredElsewhere();
          }
          if (data == null ||
              data['callee'] != number ||
              (data['voice'] == true) != args[1] ||
              data['state'] != 'ringing') {
            throw const FormatException('Call unavailable');
          }
          transaction.update(_reference(id), {
            'state': 'accepted',
            'answeredBy': deviceId,
            'answerAttempt': _attempt,
            if (args[1] == true) 'voiceAccepted': true,
            'acceptedAt': FieldValue.serverTimestamp(),
          });
        });
      } catch (error) {
        _accepted.remove(id);
        if (error is _AnsweredElsewhere) {
          onVideo?.call({'id': id, 'kind': 'answeredElsewhere'});
        }
        rethrow;
      }
      return null;
    }
    if (!_owns(id) && !['VideoDecline', 'VideoEnd'].contains(method)) {
      throw const FormatException('Call belongs to another device');
    }
    if (method == 'VideoConnected') {
      await database.runTransaction((transaction) async {
        final call = _reference(id);
        final data = (await transaction.get(call)).data();
        if (data?['state'] == 'accepted' && data?['connectedAt'] == null) {
          transaction.update(call, {
            'connectedAt': FieldValue.serverTimestamp(),
          });
        }
      });
      return null;
    }
    if (method == 'VideoEnd' || method == 'VideoDecline') {
      await _end(id, decline: method == 'VideoDecline');
      return null;
    }
    if (method == 'VideoIce') {
      final call = await _reference(id)
          .get(const GetOptions(source: Source.server));
      if (call.data()?['state'] != 'accepted') {
        throw const FormatException('Call not accepted');
      }
      return (await credentials())['iceServers'];
    }
    if (method == 'VideoSignal') {
      if (_id != id) throw StateError('Call is no longer active');
      final kind = args[1] as String;
      if (kind == 'ice' && _nextIce >= 128) return null;
      final slot = kind == 'ice' ? '${number}_ice${_nextIce++}' : kind;
      await _reference(id).collection('signals').doc(slot).set({
        'sender': number,
        'kind': kind,
        'data': args[2],
        'createdAt': FieldValue.serverTimestamp(),
      });
      return null;
    }
    throw const FormatException('Unknown video operation');
  }

  Future<void> close() async {
    _closed = true;
    final id = _id;
    onVideo?.call({'kind': 'offline'});
    await _slot?.cancel();
    if (id != null && _owns(id)) {
      try {
        await _end(id).timeout(const Duration(seconds: 3));
      } on Exception {
        /* Lease expires after disconnection. */
      }
    }
    await _unwatch();
  }
}
