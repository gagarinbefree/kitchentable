import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'diagnostics.dart';
import 'firebase_contacts.dart';
import 'client_platform.dart';
import 'firebase_encryption.dart';
import 'message_cipher.dart';
import 'secure_messages.dart';
import 'firebase_identity.dart';
import 'firebase_history.dart';
import 'firebase_calls.dart';
import 'android_calls.dart';
import 'web_push_stub.dart' if (dart.library.js_interop) 'web_push.dart';
import 'room_transport.dart';

class FirebaseDirect
    implements DirectTransport, VideoWire, AdministratorAccess {
  FirebaseDirect(this.credential);
  static const webSiteKey = String.fromEnvironment('KT_WEB_APPCHECK_SITE_KEY');
  static const webAppId = String.fromEnvironment('KT_FIREBASE_APP');
  static bool desktopConfigured(
    String project,
    String app,
    String key,
    String sender,
  ) =>
      project.isNotEmpty &&
      key.isNotEmpty &&
      sender.isNotEmpty &&
      app.startsWith('1:$sender:web:') &&
      app.split(':').last.isNotEmpty;
  static bool get configured {
    if (kIsWeb) return webSiteKey.isNotEmpty && webAppId.contains(':web:');
    return !isWindowsDesktop ||
        desktopConfigured(
          const String.fromEnvironment('KT_FIREBASE_PROJECT'),
          webAppId,
          const String.fromEnvironment('KT_FIREBASE_API_KEY'),
          const String.fromEnvironment('KT_FIREBASE_SENDER'),
        );
  }

  Future<void>? _webAppCheck;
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
  FirebaseEncryption? _encryption;
  FirebaseEncryption get encryption =>
      _encryption ?? (throw const FormatException('Disconnected'));
  final _subscriptions = <StreamSubscription<Object?>>[];
  int _generation = 0;

  FirebaseFirestore get database =>
      _database ?? (throw const FormatException('Disconnected'));
  int get number => _number ?? (throw const FormatException('Disconnected'));
  late final String deviceId = sha256
      .convert(
        utf8.encode(
          'installation/${sha256.convert([for (var i = 0; i < credential.length; i += 2) int.parse(credential.substring(i, i + 2), radix: 16)])}',
        ),
      )
      .toString();

  @visibleForTesting
  Future<String?> fetchAppCheckToken() {
    const channel = MethodChannel('kitchentable/app-check');
    return kIsWeb || isWindowsDesktop
        ? FirebaseAppCheck.instance.getToken()
        : channel.invokeMethod<String>('token');
  }

  Future<Map<String, String>> apiHeaders() async {
    // The first WebView2 session must fetch the verification scripts.
    final token = await fetchAppCheckToken().timeout(
      Duration(seconds: isWindowsDesktop ? 90 : 30),
    );
    if (token == null || token.isEmpty) {
      throw const FormatException('App Check unavailable');
    }
    return {
      'Authorization': 'Bearer $credential',
      'X-Firebase-AppCheck': token,
    };
  }

  Future<Map<String, dynamic>> turnAccess() async {
    final response = await http
        .post(
          Uri.parse('$chatServer/turn/credentials?devices=1'),
          headers: await apiHeaders(),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 403 &&
        response.body.contains('"subscriber_banned"')) {
      throw const SubscriberBanned();
    }
    if (response.statusCode != 200) {
      throw const FormatException('TURN access unavailable');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  // On Windows a failed LevelDB open aborts the native process before Dart
  // can retry. OfflineStore and the outbox persist independently of Firestore.
  @visibleForTesting
  static void configureCache(FirebaseFirestore db) {
    if (isWindowsDesktop && db.settings.persistenceEnabled != false) {
      db.settings = db.settings.copyWith(persistenceEnabled: false);
    }
  }

  Future<FirebaseApp> initialize() async {
    final app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: String.fromEnvironment('KT_FIREBASE_API_KEY'),
        authDomain: kIsWeb
            ? String.fromEnvironment('KT_FIREBASE_AUTH_DOMAIN')
            : null,
        appId: String.fromEnvironment('KT_FIREBASE_APP'),
        messagingSenderId: String.fromEnvironment('KT_FIREBASE_SENDER'),
        projectId: String.fromEnvironment('KT_FIREBASE_PROJECT'),
      ),
    );
    if (kIsWeb) {
      try {
        await (_webAppCheck ??= FirebaseAppCheck.instanceFor(app: app)
            .activate(providerWeb: ReCaptchaEnterpriseProvider(webSiteKey)));
      } catch (_) {
        _webAppCheck = null;
        rethrow;
      }
    }
    return app;
  }

  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async {
    final generation = ++_generation;
    final app = await initialize();
    final auth = FirebaseAuth.instanceFor(app: app);
    final user = auth.currentUser;
    // The Windows Firebase Auth plugin returns the token without decoded
    // claims. Re-bind the installation before opening the Firestore listeners.
    if (user == null ||
        isWindowsDesktop ||
        (await user.getIdTokenResult()).claims?['device'] != deviceId) {
      final session = await turnAccess();
      if (user != null && user.uid != session['number'].toString()) {
        throw const FormatException('Installation revoked');
      }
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
    diagnostics.headers = apiHeaders;
    unawaited(diagnostics.flush());
    _database = FirebaseFirestore.instanceFor(app: app);
    configureCache(database);
    final subscriber = database.collection('subscribers').doc('$number');
    try {
      await subscriber
          .collection('contacts')
          .limit(1)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 15));
    } on FirebaseException catch (error) {
      // A cached Firebase login can outlive an account suspension.
      if (error.code == 'permission-denied') await turnAccess();
      rethrow;
    }
    if (generation != _generation) return;
    _calls = FirebaseCalls(
      database,
      number,
      turnAccess,
      deviceId,
      _startGroupVideo,
    )..onVideo = (event) => _onVideo?.call(event);
    _calls!.start();
    _encryption?.close();
    _encryption = FirebaseEncryption(database, number, credential);
    await encryption.forSending();
    if (generation != _generation) return;
    void changed(Object? _) {
      if (generation == _generation) onMessage();
    }

    void failed(Object _) {
      if (generation == _generation) onClose();
    }

    // A listener can fall back to local snapshots without an error when the
    // socket drops. Require a server snapshot before treating this as a drop.
    var confirmed = false;
    _subscriptions.add(
      subscriber
          .collection('contacts')
          .snapshots(includeMetadataChanges: true)
          .listen((snapshot) {
            if (snapshot.metadata.isFromCache) {
              if (confirmed && generation == _generation) onClose();
              return;
            }
            confirmed = true;
            changed(snapshot);
          }, onError: failed),
    );
    _subscriptions.add(
      subscriber
          .collection('messages')
          .orderBy('id', descending: true)
          .limit(1)
          .snapshots()
          .listen(changed, onError: failed),
    );
    if (kIsWeb) unawaited(syncWebCalls());
    if (isAndroidDevice) unawaited(registerAndroidCalls());
  }

  @override
  Future<int> myNumber() async => number;

  @override
  Stream<MessageRemovals> watchRemovals(int owner) => database
      .collection('subscribers/$owner/removals')
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache)
      .map((snapshot) {
        final direct = <int>{};
        final edits = <int, int>{};
        final reactions = <int, int>{};
        final photos = <String>{};
        final groups = <String, Object>{};
        for (final doc in snapshot.docs) {
          final data = doc.data();
          if (data['directId'] case final int id) direct.add(id);
          if (data['reactionId'] case final int id) {
            reactions[id] = data['vote'] as int;
          }
          if (data['editedId'] case final int id) {
            edits[id] = data['revision'] as int;
          }
          if (data['photoId'] case final String id) photos.add(id);
          if (data['group'] case final String group) {
            final at = data['at'] as Timestamp;
            final previous = groups[group] as Timestamp?;
            if (previous == null || at.compareTo(previous) > 0) {
              groups[group] = at;
            }
          }
        }
        return MessageRemovals(
          direct: direct,
          photos: photos,
          groups: groups,
          edits: edits,
          reactions: reactions,
        );
      });

  Future<void> _startGroupVideo(String id, String group) async {
    final response = await http
        .post(
          Uri.parse('$chatServer/calls/group'),
          headers: {...await apiHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode({'id': id, 'group': group}),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 413) throw const GroupVideoTooLarge();
    if (response.statusCode != 204) {
      throw const FormatException('Group unavailable');
    }
  }

  @override
  Future<void> react(String id, int vote, {String? group}) async {
    final response = await http
        .post(
          Uri.parse('$chatServer/messages/react'),
          headers: {...await apiHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode({'id': id, 'group': ?group, 'vote': vote}),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 204) {
      if (const {400, 403, 404, 409, 422}.contains(response.statusCode)) {
        throw const ChangeRejected();
      }
      throw const FormatException('Reaction failed');
    }
  }

  @override
  Future<void> deleteMessage(String id, {String? group}) async {
    final response = await http
        .post(
          Uri.parse('$chatServer/messages/delete'),
          headers: {...await apiHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode({'id': id, 'group': ?group}),
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 204) {
      if (const {400, 403, 404, 409, 422}.contains(response.statusCode)) {
        throw const ChangeRejected();
      }
      throw const FormatException('Message deletion failed');
    }
  }

  @override
  Future<ContactDirectory> contacts() async {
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
    return Future.wait(snapshot.docs.map(_decodeMessage));
  }

  @override
  Future<Message?> reread(String documentId) async {
    final doc = await database
        .doc('subscribers/$number/messages/$documentId')
        .get(const GetOptions(source: Source.server));
    if (!doc.exists) return null;
    return _decodeMessage(doc);
  }

  Future<Message> _decodeMessage(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) async {
    final data = doc.data()!;
    if (data.containsKey('cipher')) {
      final header = MessageHeader.direct(
        sender: data['sender'] as int,
        recipient: data['recipient'] as int,
        id: doc.id,
        replyTo: data['replyTo'] as String?,
      );
      data['body'] = await encryption.read(header, data);
    }
    return firebaseMessage(data, documentId: doc.id);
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
      _progress(owner, peer)
          .snapshots(includeMetadataChanges: true)
          .where((s) => !s.metadata.isFromCache)
          .map((snapshot) {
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
    await database.monitoredTransaction((tx) async {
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
  @override
  Future<String> createInvite() async {
    final random = Random.secure();
    final token = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final bytes = [
      for (var i = 0; i < token.length; i += 2)
        int.parse(token.substring(i, i + 2), radix: 16),
    ];
    final digest = sha256.convert(bytes).toString();
    final marker = database.collection('contactInviteOwners').doc('$number');
    final invitation = database.collection('contactInvites').doc(digest);
    await database.monitoredTransaction((transaction) async {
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

  Future<Map<String, dynamic>> _adminRequest(
    String path,
    Map<String, Object?> data,
  ) async {
    final response = await http
        .post(
          Uri.parse('$chatServer/contacts/$path'),
          headers: {...await apiHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode(data),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw const FormatException('Administrator request failed');
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  @override
  Future<void> decideApproval(String id, bool approve) async {
    await _adminRequest('resolve', {
      'id': id,
      'action': approve ? 'approve' : 'reject',
    });
  }

  @override
  Future<String> administratorName() async =>
      (await _adminRequest('profile', {'name': null}))['name'] as String;

  @override
  Future<bool> moderation(int number, {bool? banned}) async =>
      (await _adminRequest('moderation', {
            'number': number,
            'banned': banned,
          }))['banned']
          as bool;

  @override
  Future<void> shareContactProfile(String name) async {
    final response = await http
        .post(
          Uri.parse('$chatServer/contacts/profile'),
          headers: {...await apiHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode({'name': name}),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 204) {
      throw const FormatException('Contact profile unavailable');
    }
  }

  @override
  Future<ContactApproval> requestApproval(String token) =>
      _requestApproval({'token': token});

  @override
  Future<ContactApproval> requestNumberApproval(int peer) =>
      _requestApproval({'number': peer});

  Future<ContactApproval> _requestApproval(Map<String, Object> input) async {
    final response = await http
        .post(
          Uri.parse('$chatServer/contacts/requests'),
          headers: {...await apiHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode(input),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw FormatException(switch (response.statusCode) {
        410 => 'Срок действия QR-кода истёк. Попросите новый код.',
        429 => 'Слишком много заявок. Повторите позже.',
        409 when input.containsKey('number') =>
          'Абонент уже в списке или есть другая заявка.',
        409 => 'Этот код уже использован или есть другая заявка.',
        _ => 'Не удалось отправить заявку. Проверьте соединение и повторите.',
      });
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return ContactApproval(
      data['id'] as String,
      data['peer'] as int,
      data['status'] as String,
      DateTime.parse(data['expiresAt'] as String),
    );
  }

  @override
  Stream<ContactApproval?> watchApproval(int owner) => FirebaseFirestore
      .instance
      .doc('subscribers/$owner/approval/current')
      .snapshots()
      .map((doc) {
        final data = doc.data();
        if (data == null) return null;
        return ContactApproval(
          data['id'] as String,
          data['peer'] as int,
          data['status'] as String,
          (data['expiresAt'] as Timestamp).toDate(),
        );
      });

  @override
  Stream<List<int>> legacyHiddenContacts(int owner) => database
      .collection('subscribers/$owner/contacts')
      .where('hidden', isEqualTo: true)
      .snapshots()
      .map((s) => [for (final doc in s.docs) doc.data()['peer'] as int]);

  @override
  Future<void> restoreLegacyContact(int peer) =>
      _contact(number, peer).update({'hidden': false});

  @override
  Stream<Map<String, int>> hiddenChats(int owner) => database
      .collection('subscribers/$owner/hiddenChats')
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.isFromCache && !s.metadata.hasPendingWrites)
      .map(
        (s) => {
          for (final doc in s.docs)
            doc.id: (doc.data()['at'] as Timestamp).microsecondsSinceEpoch,
        },
      );

  List<String> _pins(Map<String, dynamic>? data) =>
      (data?['order'] as String? ?? '')
          .split(',')
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList();

  @override
  Stream<List<String>> watchPins(int owner) => database
      .doc('subscribers/$owner/preferences/pins')
      .snapshots(includeMetadataChanges: true)
      .where(
        (doc) => !doc.metadata.isFromCache && !doc.metadata.hasPendingWrites,
      )
      .map((doc) => _pins(doc.data()));

  @override
  Future<void> changePin(PinChange change) => _updatePins(change);

  @override
  Future<void> hideChat(String key) async {
    if (key == 'chat:$administratorNumber') return;
    await _updatePins(PinChange(key, false), hide: true);
  }

  Future<void> _updatePins(PinChange change, {bool hide = false}) {
    final pins = database.doc('subscribers/$number/preferences/pins');
    final hidden = database.doc(
      'subscribers/$number/hiddenChats/${change.key}',
    );
    return database.monitoredTransaction<void>((tx) async {
      final data = (await tx.get(pins)).data();
      if (change.pinned && (await tx.get(hidden)).exists) return;
      final order = change.apply(_pins(data)).map((key) => '$key,').join();
      if (order != (data?['order'] ?? '')) {
        tx.set(pins, {'order': order, 'at': FieldValue.serverTimestamp()});
      }
      if (hide) tx.set(hidden, {'at': FieldValue.serverTimestamp()});
    });
  }

  @override
  Future<void> restoreChat(String key, int hiddenAt) async {
    final reference = database.doc('subscribers/$number/hiddenChats/$key');
    await database.monitoredTransaction((transaction) async {
      final snapshot = await transaction.get(reference);
      // Another linked device may already have hidden the chat again.
      final at = snapshot.data()?['at'] as Timestamp?;
      if (at?.microsecondsSinceEpoch == hiddenAt) {
        transaction.delete(reference);
      }
    });
  }

  @override
  Future<int> sendTo(
    int peer,
    String token,
    String text, {
    String? replyTo,
  }) async {
    final body = text.trim();
    if (peer <= 0 ||
        peer == number ||
        body.isEmpty ||
        utf8.encode(body).length > 32000 ||
        !RegExp(r'^[0-9a-f-]{36}$').hasMatch(token)) {
      throw const FormatException('Invalid message');
    }
    final subscriber = database.collection('subscribers').doc('$number');
    final secure = await encryption.forSending();
    final request = subscriber.collection('sent').doc(token);
    final counter = database.collection('system').doc('messageCounter');
    for (var attempt = 0; ; attempt++) {
      int? proposedId;
      try {
        return await encryptedWrite<int, Transaction>(
          database.monitoredTransaction<int>,
          (transaction) async {
            final previous = await transaction.get(request);
            if (previous.exists) {
              return secure.checkRetry(previous.data()!, peer, body, replyTo);
            }
            final first = await transaction.get(_contact(number, peer));
            final state = await transaction.get(counter);
            if (!first.exists || !state.exists) {
              throw const FormatException('Contact required');
            }
            final id = (state.data()!['lastId'] as int) + 1;
            proposedId = id;
            final payload = await secure.forSend(
              MessageHeader.direct(
                sender: number,
                recipient: peer,
                id: '$id',
                replyTo: replyTo,
              ),
              body,
              {peer},
            );
            final data = {
              'id': id,
              'sender': number,
              'recipient': peer,
              ...payload,
              'replyTo': ?replyTo,
              'token': token,
              'sentAt': FieldValue.serverTimestamp(),
            };
            transaction.set(counter, {'lastId': id});
            transaction.set(database.collection('messageCommits').doc('$id'), {
              'sender': number,
              'recipient': peer,
              'token': token,
            });
            transaction.set(request, {
              'id': id,
              'recipient': peer,
              'body': payload['cipher'] ?? payload['body'],
              if (!payload.containsKey('cipher')) 'plain': true,
              'replyTo': ?replyTo,
            });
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
          },
        );
      } on FirebaseException catch (error) {
        if (error.code != 'permission-denied' || attempt == 4) rethrow;
        final previous = await request.get(
          const GetOptions(source: Source.server),
        );
        if (previous.exists) {
          return secure.checkRetry(previous.data()!, peer, body, replyTo);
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
    _encryption?.close();
    _encryption = null;
    _database = null;
    _number = null;
  }
}
