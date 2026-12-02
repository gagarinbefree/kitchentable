import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'firebase_contacts.dart';
import 'firebase_identity.dart';
import 'firebase_history.dart';
import 'firebase_calls.dart';
import 'android_calls.dart';
import 'room_transport.dart';

class FirebaseDirect implements DirectTransport, VideoWire {
  FirebaseDirect(this.credential);
  final String credential;
  FirebaseCalls? _calls;
  void Function(Map<String, dynamic>)? _onVideo;
  @override
  set onVideo(void Function(Map<String, dynamic>)? listener) =>
      _onVideo = listener;
  @override
  Future<Object?> video(String method, List<Object> args) async {
    final calls = _calls;
    if (calls == null) throw const FormatException('Disconnected');
    return calls.video(method, args);
  }

  FirebaseFirestore? _database;
  int? _number;
  final _subscriptions = <StreamSubscription<Object?>>[];
  int _generation = 0;

  FirebaseFirestore get database =>
      _database ?? (throw const FormatException('Disconnected'));
  int get number => _number ?? (throw const FormatException('Disconnected'));

  Future<Map<String, dynamic>> turnAccess() async {
    final response = await http
        .post(
          Uri.parse('$chatServer/turn/credentials'),
          headers: {'Authorization': 'Bearer $credential'},
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw const FormatException('TURN access unavailable');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async {
    final generation = ++_generation;
    final app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: String.fromEnvironment('KT_FIREBASE_API_KEY'),
        appId: String.fromEnvironment('KT_FIREBASE_APP'),
        messagingSenderId: String.fromEnvironment('KT_FIREBASE_SENDER'),
        projectId: String.fromEnvironment('KT_FIREBASE_PROJECT'),
      ),
    );
    final auth = FirebaseAuth.instanceFor(app: app);
    if (auth.currentUser == null) {
      final session = await turnAccess();
      await bindSubscriber(
        session['number'] as int,
        currentUid: null,
        exchange: () async => (await auth.signInWithCustomToken(
          session['firebaseToken'] as String,
        )).user?.uid,
      );
    }
    final ownNumber = int.tryParse(auth.currentUser!.uid);
    if (ownNumber == null || ownNumber <= 0) {
      throw const FormatException('Invalid subscriber');
    }
    if (generation != _generation) return;
    _number = ownNumber;
    _database = FirebaseFirestore.instanceFor(app: app);
    final subscriber = database.collection('subscribers').doc('$number');
    await subscriber
        .collection('contacts')
        .limit(1)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 15));
    if (generation != _generation) return;
    void changed(Object? _) {
      if (generation == _generation) onMessage();
    }

    void failed(Object _) {
      if (generation == _generation) onClose();
    }

    _subscriptions.add(
      subscriber
          .collection('contacts')
          .snapshots()
          .listen(changed, onError: failed),
    );
    _subscriptions.add(
      subscriber
          .collection('messages')
          .orderBy('id', descending: true)
          .limit(1)
          .snapshots()
          .listen(changed, onError: failed),
    );
    _calls = FirebaseCalls(database, number, turnAccess)
      ..onVideo = (event) => _onVideo?.call(event);
    _calls!.start();
    unawaited(registerAndroidCalls());
  }

  @override
  Future<int> myNumber() async => number;
  @override
  Future<List<int>> contacts() async {
    final snapshot = await database
        .collection('subscribers')
        .doc('$number')
        .collection('contacts')
        .get(const GetOptions(source: Source.server));
    return visibleFirebaseContacts(snapshot.docs.map((doc) => doc.data()));
  }

  @override
  Future<List<Message>> history(int after) async {
    final snapshot = await database
        .collection('subscribers')
        .doc('$number')
        .collection('messages')
        .where('id', isGreaterThan: after)
        .orderBy('id')
        .limit(200)
        .get(const GetOptions(source: Source.server));
    return snapshot.docs.map((doc) => firebaseMessage(doc.data())).toList();
  }

  CollectionReference<Map<String, dynamic>> _progress(
    int sender,
    int recipient,
  ) => FirebaseFirestore.instance
      .collection('subscribers')
      .doc('$sender')
      .collection('receipts')
      .doc('$recipient')
      .collection('progress');

  @override
  Stream<ReceiptProgress> watchReceipts(int owner, int peer) =>
      _progress(owner, peer).snapshots().map((snapshot) {
        final ids = {
          for (final doc in snapshot.docs) doc.id: doc.data()['id'] as int,
        };
        return ReceiptProgress(
          delivered: ids['delivered'] ?? 0,
          read: ids['read'] ?? 0,
        );
      });

  @override
  Future<void> acknowledge(Message message, ReceiptKind kind) async {
    if (message.recipient != number || message.token == null) return;
    final reference = _progress(message.sender, number).doc(kind.name);
    await database.runTransaction((tx) async {
      final previous = await tx.get(reference);
      if ((previous.data()?['id'] as int? ?? 0) < message.id) {
        tx.set(reference, {'id': message.id, 'token': message.token});
      }
    });
  }

  DocumentReference<Map<String, dynamic>> _contact(int owner, int peer) =>
      database
          .collection('subscribers')
          .doc('$owner')
          .collection('contacts')
          .doc('$peer');
  String _digest(String token) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) {
      throw const FormatException('Invalid QR');
    }
    final bytes = [
      for (var i = 0; i < token.length; i += 2)
        int.parse(token.substring(i, i + 2), radix: 16),
    ];
    return sha256.convert(bytes).toString();
  }

  bool _available(Map<String, dynamic> data) {
    final created = data['createdAt'];
    final expires = data['expiresAt'];
    final deadline = created is Timestamp
        ? created.toDate().add(const Duration(minutes: 5))
        : expires is Timestamp
        ? expires.toDate()
        : null;
    final owner = data['owner'];
    final claimed = data['claimedBy'];
    return owner is int &&
        owner != number &&
        deadline != null &&
        deadline.isAfter(DateTime.now()) &&
        (claimed == 0 || claimed == number);
  }

  @override
  Future<String> createInvite() async {
    final random = Random.secure();
    final token = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final digest = _digest(token);
    final marker = database.collection('contactInviteOwners').doc('$number');
    final invitation = database.collection('contactInvites').doc(digest);
    await database.runTransaction((transaction) async {
      final previous = await transaction.get(marker);
      final oldDigest = previous.data()?['digest'];
      if (oldDigest is String && oldDigest != digest) {
        transaction.delete(
          database.collection('contactInvites').doc(oldDigest),
        );
      }
      transaction.set(invitation, {
        'owner': number,
        'claimedBy': 0,
        'createdAt': FieldValue.serverTimestamp(),
      });
      transaction.set(marker, {'digest': digest});
    });
    return token;
  }

  @override
  Future<int> previewInvite(String token) async {
    final snapshot = await database
        .collection('contactInvites')
        .doc(_digest(token))
        .get(const GetOptions(source: Source.server));
    final data = snapshot.data();
    if (data == null || !_available(data)) {
      throw const FormatException('QR invitation unavailable');
    }
    return data['owner'] as int;
  }

  @override
  Future<int> acceptInvite(String token) {
    final digest = _digest(token);
    final invitation = database.collection('contactInvites').doc(digest);
    return database.runTransaction((transaction) async {
      final snapshot = await transaction.get(invitation);
      final data = snapshot.data();
      if (data == null || !_available(data)) {
        throw const FormatException('QR invitation unavailable');
      }
      final owner = data['owner'] as int;
      if (data['claimedBy'] == number) return owner;
      transaction.update(invitation, {'claimedBy': number});
      transaction.set(_contact(owner, number), {
        'peer': number,
        'hidden': false,
        'invite': digest,
      });
      transaction.set(_contact(number, owner), {
        'peer': owner,
        'hidden': false,
        'invite': digest,
      });
      return owner;
    });
  }

  @override
  Future<void> hideContact(int peer) async {
    await database.runTransaction((transaction) async {
      final reference = _contact(number, peer);
      final snapshot = await transaction.get(reference);
      if (snapshot.exists && snapshot.data()!['hidden'] != true) {
        transaction.update(reference, {'hidden': true});
      }
    });
  }

  @override
  Future<int> sendTo(int peer, String token, String text) async {
    final body = text.trim();
    if (peer <= 0 ||
        peer == number ||
        body.isEmpty ||
        utf8.encode(body).length > 32000 ||
        !RegExp(r'^[0-9a-f-]{36}$').hasMatch(token)) {
      throw const FormatException('Invalid message');
    }
    final subscriber = database.collection('subscribers').doc('$number');
    final request = subscriber.collection('sent').doc(token);
    final counter = database.collection('system').doc('messageCounter');
    for (var attempt = 0; ; attempt++) {
      int? proposedId;
      try {
        return await database.runTransaction((transaction) async {
          final previous = await transaction.get(request);
          if (previous.exists) {
            final data = previous.data()!;
            if (data['recipient'] != peer || data['body'] != body) {
              throw const FormatException('Conflicting message token');
            }
            return data['id'] as int;
          }
          final first = await transaction.get(_contact(number, peer));
          final state = await transaction.get(counter);
          if (!first.exists || !state.exists) {
            throw const FormatException('Contact required');
          }
          final id = (state.data()!['lastId'] as int) + 1;
          proposedId = id;
          final data = {
            'id': id,
            'sender': number,
            'recipient': peer,
            'body': body,
            'token': token,
            'sentAt': FieldValue.serverTimestamp(),
          };
          transaction.set(counter, {'lastId': id});
          transaction.set(database.collection('messageCommits').doc('$id'), {
            'sender': number,
            'recipient': peer,
            'token': token,
          });
          transaction.set(request, {'id': id, 'recipient': peer, 'body': body});
          transaction.set(subscriber.collection('messages').doc('$id'), data);
          transaction.set(
            database
                .collection('subscribers')
                .doc('$peer')
                .collection('messages')
                .doc('$id'),
            data,
          );
          transaction.update(_contact(peer, number), {'hidden': false});
          return id;
        });
      } on FirebaseException catch (error) {
        if (error.code != 'permission-denied' || attempt == 4) rethrow;
        final previous = await request.get(
          const GetOptions(source: Source.server),
        );
        if (previous.exists) {
          final data = previous.data()!;
          if (data['recipient'] != peer || data['body'] != body) {
            throw const FormatException('Conflicting message token');
          }
          return data['id'] as int;
        }
        final latest = await counter.get(
          const GetOptions(source: Source.server),
        );
        final proposed = proposedId;
        if (proposed == null ||
            (latest.data()?['lastId'] as int? ?? 0) < proposed) {
          rethrow;
        }
      }
    }
  }

  @override
  Future<void> close() async {
    _generation++;
    final calls = _calls;
    _calls = null;
    await calls?.close();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    _database = null;
    _number = null;
  }
}
