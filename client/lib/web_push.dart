import 'dart:convert';
import 'dart:js_interop';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import 'localization.dart';
import 'web_notification_settings.dart';

VoidCallback listenForWebCalls(VoidCallback onCall) {
  try {
    final workers = web.window.navigator.serviceWorker;
    final handler = ((web.MessageEvent event) {
      final message = event.data.dartify();
      if (message is Map && message['type'] == 'incoming-call') onCall();
    }).toJS;
    workers.addEventListener('message', handler);
    return () => workers.removeEventListener('message', handler);
  } catch (_) {
    // Web Push can be unavailable outside a secure context.
    return () {};
  }
}

@JS('ktCallPush.availability')
external JSString _permission();
@JS('ktCallPush')
external JSObject? get _pushBridge;
@JS('ktCallPush.subscription')
external JSPromise<JSString> _current();
@JS('ktCallPush.enable')
external JSPromise<JSString> _enable(JSString publicKey);
@JS('ktCallPush.disable')
external JSPromise<JSAny?> _disable();

const _key = String.fromEnvironment('KT_WEB_PUSH_KEY');
Future<DocumentReference<Map<String, dynamic>>> _registration() async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) throw StateError('Offline');
  final device = (await user.getIdTokenResult()).claims?['device'];
  if (device is! String || device.length != 64) {
    throw StateError('Missing installation');
  }
  return FirebaseFirestore.instance.doc(
    'subscribers/${user.uid}/push/web_$device',
  );
}

Future<void> _save(
  DocumentReference<Map<String, dynamic>> doc,
  String encoded,
) async {
  final subscription = jsonDecode(encoded) as Map<String, dynamic>;
  final keys = subscription['keys'] as Map<String, dynamic>;
  final fields = {
    'language': strings.localeName,
    'endpoint': subscription['endpoint'] as String,
    'p256dh': keys['p256dh'] as String,
    'auth': keys['auth'] as String,
  };
  final previous = (await doc.get(const GetOptions(source: Source.server)))
      .data();
  if (fields.entries.any((e) => previous?[e.key] != e.value)) {
    await doc.set({...fields, 'updatedAt': FieldValue.serverTimestamp()});
  }
}

Future<void> syncWebCalls() async {
  try {
    final doc = await _registration();
    final endpoint = (await _current().toDart).toDart;
    if (endpoint.isNotEmpty) await _save(doc, endpoint);
  } catch (_) {
    // Retry an existing subscription on reconnect. Never prompt during startup.
  }
}

class WebCallSettings extends StatelessWidget {
  const WebCallSettings({super.key});
  @override
  Widget build(BuildContext context) => WebNotificationSettings(
    configured: _key.isNotEmpty && _pushBridge != null,
    permission: () =>
        _pushBridge == null ? 'unavailable' : _permission().toDart,
    subscribe: () async {
      await _enable(_key.toJS).toDart;
    },
    current: () async => (await _current().toDart).toDart,
    save: (encoded) async => _save(await _registration(), encoded),
    disable: () async {
      final doc = await _registration();
      await _disable().toDart;
      await doc.delete();
    },
  );
}
