import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:signalr_netcore/signalr_client.dart';

import 'firebase_identity.dart';
import 'firebase_contacts.dart';
import 'firebase_history.dart';

const chatServer = String.fromEnvironment(
  'CHAT_SERVER',
  defaultValue: 'http://192.168.31.84:8787',
);

class Message {
  const Message(
    this.id,
    this.sender,
    this.text,
    this.time, {
    required this.recipient,
  });
  factory Message.fromJson(Map<String, dynamic> json) => Message(
    json['id'] as int,
    json['sender'] as int,
    json['body'] as String,
    DateTime.parse(json['sentAt'] as String).toLocal(),
    recipient: json['recipient'] as int,
  );
  final int recipient;
  final int id;
  final int sender;
  final String text;
  final DateTime time;
}

abstract interface class DirectTransport {
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose);
  Future<List<Message>> history(int after);
  Future<void> close();
  Future<int> myNumber();
  Future<List<int>> contacts();
  Future<String> createInvite();
  Future<int> previewInvite(String token);
  Future<int> acceptInvite(String token);
  Future<void> hideContact(int peer);
  Future<void> sendTo(int number, String token, String text);
}

abstract interface class VideoWire {
  set onVideo(void Function(Map<String, dynamic>)? listener);
  Future<Object?> video(String method, List<Object> args);
}

class SignalRDirect implements DirectTransport, VideoWire {
  @override
  void Function(Map<String, dynamic>)? onVideo;
  @override
  Future<Object?> video(String method, List<Object> args) =>
      _request(method, args);
  SignalRDirect(this.credential);
  final String credential;
  HubConnection? _hub;
  Timer? _authRetry;
  Future<void>? _firebaseAuth;

  Future<void> _bindFirebase(HubConnection hub, int number) async {
    try {
      await signInSubscriber(
        number,
        () async =>
            await hub
                    .invoke('FirebaseToken')
                    .timeout(const Duration(seconds: 12))
                as String,
      );
    } on Exception {
      if (identical(_hub, hub)) {
        _authRetry = Timer(
          const Duration(seconds: 30),
          () => _bindFirebase(hub, number),
        );
      }
    }
  }

  @override
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose) async {
    final hub = HubConnectionBuilder()
        .withUrl(
          '$chatServer/direct',
          options: HttpConnectionOptions(
            transport: HttpTransportType.WebSockets,
            skipNegotiation: true,
            accessTokenFactory: () async => credential,
          ),
        )
        .build();
    _hub = hub;
    hub.on('MessagesAvailable', (_) => onMessage());
    hub.on('ContactsChanged', (_) => onMessage());
    hub.on('VideoEvent', (args) {
      if (!identical(_hub, hub)) return;
      if (args?.firstOrNull case final Map event) {
        onVideo?.call(Map<String, dynamic>.from(event));
      }
    });
    hub.onclose(({error}) {
      if (identical(_hub, hub)) onVideo?.call({'kind': 'offline'});
      onClose();
    });
    await hub.start()?.timeout(const Duration(seconds: 12));
    try {
      await video('VideoReady', []);
    } on Exception {
      // Messaging is available during a rolling upgrade from a text-only server.
    }
  }

  HubConnection get _connected =>
      _hub ?? (throw const FormatException('Disconnected'));

  @override
  Future<List<Message>> history(int after) async {
    final data = await _connected
        .invoke('History', args: [after])
        .timeout(const Duration(seconds: 12));
    final serverHistory = (data as List)
        .map((row) => Message.fromJson(row as Map<String, dynamic>))
        .toList();
    if (!const bool.fromEnvironment('KT_FIREBASE_AUTH')) return serverHistory;
    try {
      await _firebaseAuth?.timeout(const Duration(seconds: 10));
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return serverHistory;
      final snapshot = await FirebaseFirestore.instance
          .collection('subscribers')
          .doc(user.uid)
          .collection('messages')
          .where('id', isGreaterThan: after)
          .orderBy('id')
          .limit(200)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      final messages = snapshot.docs
          .map((doc) => firebaseMessage(doc.data()))
          .toList();
      return sameMessages(messages, serverHistory) ? messages : serverHistory;
    } on Exception {
      return serverHistory;
    }
  }

  @override
  Future<void> close() async {
    _authRetry?.cancel();
    final previous = _hub;
    if (previous != null) onVideo?.call({'kind': 'offline'});
    _hub = null;
    try {
      await previous?.stop();
    } on Exception {
      /* The connection is already closing. */
    }
  }

  Future<Object?> _request(String method, [List<Object>? args]) => _connected
      .invoke(method, args: args)
      .timeout(const Duration(seconds: 10));
  @override
  Future<int> myNumber() async {
    final hub = _connected;
    final number = await _request('MyNumber') as int;
    if (const bool.fromEnvironment('KT_FIREBASE_AUTH') &&
        identical(_hub, hub)) {
      _firebaseAuth = _bindFirebase(hub, number);
    }
    return number;
  }

  @override
  Future<List<int>> contacts() async {
    final serverContacts = (await _request('Contacts') as List).cast<int>();
    if (!const bool.fromEnvironment('KT_FIREBASE_AUTH')) return serverContacts;
    try {
      await _firebaseAuth?.timeout(const Duration(seconds: 10));
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return serverContacts;
      final snapshot = await FirebaseFirestore.instance
          .collection('subscribers')
          .doc(user.uid)
          .collection('contacts')
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      final contacts = visibleFirebaseContacts(
        snapshot.docs.map((doc) => doc.data()),
      );
      return listEquals(contacts, serverContacts) ? contacts : serverContacts;
    } on Exception {
      return serverContacts;
    }
  }

  @override
  Future<String> createInvite() async =>
      await _request('CreateInvite') as String;
  @override
  Future<int> previewInvite(String token) async =>
      await _request('PreviewInvite', [token]) as int;
  @override
  Future<int> acceptInvite(String token) async =>
      await _request('AcceptInvite', [token]) as int;
  @override
  Future<void> hideContact(int peer) async {
    await _request('HideContact', [peer]);
  }

  @override
  Future<void> sendTo(int number, String token, String text) async {
    await _request('SendTo', [number, token, text]);
  }
}

Future<void> reportDiagnostic(String code) async {
  if (!const bool.fromEnvironment('HAWK_ENABLED')) return;
  final client = http.Client();
  try {
    await client
        .post(Uri.parse('$chatServer/diagnostics/$code'))
        .timeout(const Duration(seconds: 3));
  } on Exception {
    // Reporting must also work as a no-op when the device is offline.
  } finally {
    client.close();
  }
}
