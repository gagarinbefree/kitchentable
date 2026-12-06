import 'dart:js_interop';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

@JS('ktCallPush.availability')
external JSString _permission();
@JS('ktCallPush.current')
external JSPromise<JSString> _current();
@JS('ktCallPush.enable')
external JSPromise<JSString> _enable(JSString publicKey);
@JS('ktCallPush.disable')
external JSPromise<JSAny?> _disable();

const _key = String.fromEnvironment('KT_WEB_PUSH_KEY');
DocumentReference<Map<String, dynamic>> _registration() {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw StateError('Offline');
  return FirebaseFirestore.instance.doc('subscribers/$uid/push/web');
}

Future<void> _save(
  DocumentReference<Map<String, dynamic>> doc,
  String endpoint,
) async {
  if ((await doc.get(const GetOptions(source: Source.server)))
          .data()?['endpoint'] !=
      endpoint) {
    await doc.set({
      'endpoint': endpoint,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }
}

Future<void> syncWebCalls() async {
  try {
    final doc = _registration();
    final endpoint = (await _current().toDart).toDart;
    if (endpoint.isNotEmpty) await _save(doc, endpoint);
  } catch (_) {
    // Retry an existing subscription on reconnect. Never prompt during startup.
  }
}

class WebCallSettings extends StatefulWidget {
  const WebCallSettings({super.key});
  @override
  State<WebCallSettings> createState() => _WebCallSettingsState();
}

class _WebCallSettingsState extends State<WebCallSettings> {
  String status = 'loading';
  String? error;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    var next = _permission().toDart;
    if (next == 'granted') {
      try {
        final endpoint = (await _current().toDart).toDart;
        if (endpoint.isEmpty) {
          next = 'default';
        } else {
          await _save(_registration(), endpoint);
        }
      } catch (_) {
        next = 'retry';
      }
    }
    if (mounted) setState(() => status = next);
  }

  Future<void> _toggle() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final doc = _registration();
      if (status == 'granted') {
        await _disable().toDart;
        await doc.delete();
      } else {
        final endpoint = (await _enable(_key.toJS).toDart).toDart;
        if (endpoint.isNotEmpty) await _save(doc, endpoint);
      }
      await _refresh();
    } catch (_) {
      if (mounted) {
        setState(() {
          status = 'retry';
          error = 'Проверьте подключение и повторите попытку.';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final available =
        ['default', 'granted', 'retry'].contains(status) && _key.isNotEmpty;
    final label = switch (status) {
      'install' => 'В Safari выберите «Поделиться» → «На экран Домой» и откройте KitchenTable с иконки.',
      'denied' =>
        'Разрешите уведомления в Настройки → Уведомления → KitchenTable.',
      'unsupported' =>
        'На iPhone требуется iOS 16.4 или новее и запуск с экрана «Домой».',
      'granted' => 'Уведомления включены. Нажмите, чтобы выключить.',
      'loading' => 'Проверяем разрешение…',
      _ =>
        _key.isEmpty
            ? 'Уведомления недоступны в этой сборке.'
            : 'Включить уведомления о звонках',
    };
    return ListTile(
      leading: const Icon(Icons.notifications_active_outlined),
      title: const Text('Входящие звонки'),
      subtitle: Text(error ?? label),
      trailing: busy
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(),
            )
          : null,
      onTap: available && !busy ? _toggle : null,
    );
  }
}
