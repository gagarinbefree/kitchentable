import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'device_link.dart';
import 'device_services.dart';
import 'firebase_transport.dart';
import 'messaging_keys.dart';
import 'room_transport.dart';

class DeviceError implements Exception {
  const DeviceError(this.message, [this.status]);
  final int? status;
  final String message;
}

class DeviceAccess {
  DeviceAccess(this.api, this.prefs);
  final FirebaseDirect api;
  final SharedPreferencesAsync prefs;
  String get credential => api.credential;

  Future<Map<String, dynamic>> post(
    String path,
    String id, [
    Map<String, dynamic> fields = const {},
  ]) async {
    await api.initialize();
    final response = await http
        .post(
          Uri.parse('$chatServer/devices/$path'),
          headers: {
            ...await api.apiHeaders(),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'id': id, ...fields}),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw DeviceError(switch (response.statusCode) {
        410 => 'Заявка закрыта или срок истёк.',
        409 => 'Данные устройства изменились. Откройте приложение заново.',
        429 => 'Слишком много попыток. Попробуйте позже.',
        _ => 'Не удалось подключиться. Повторите попытку.',
      }, response.statusCode);
    }
    return response.body.isEmpty
        ? {}
        : jsonDecode(response.body) as Map<String, dynamic>;
  }

  Future<void> link(DeviceTicket ticket, Map<int?, String> names) async {
    final seed = await accountSeed(credential);
    try {
      final key = await publicMessagingKey(seed);
      if (key != await (await api.encryption.messages).publicKey) {
        throw const DeviceError('Проверьте ключ устройства.');
      }
      await post('link', ticket.id, {
        'packet': await ticket.seal(api.number, seed, names),
        'key': key,
      });
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  // Serialise commits with the same browser lock that guards the installation.
  Future<String> update(String expected, String? next) => withInstallationLock(
    () async {
      if (await prefs.getString(setupKey) != expected) {
        throw const DeviceError(
          'Настройка изменилась в другой вкладке. Откройте приложение заново.',
        );
      }
      if (next == null) {
        await prefs.remove(setupKey);
      } else {
        await prefs.setString(setupKey, next);
      }
      return next ?? '';
    },
  );

  Future<String> start(int? number) async {
    final random = Random.secure();
    final nonce = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final digest = sha256.convert([
      for (var i = 0; i < credential.length; i += 2)
        int.parse(credential.substring(i, i + 2), radix: 16),
    ]);
    final id = sha256.convert(utf8.encode('$digest:$nonce')).toString();
    final state = jsonEncode({'id': id, 'number': number, 'nonce': nonce});
    await update('', state);
    return state;
  }

  Future<void> create() async {
    await update('', null);
  }

  Future<void> cancel(String state) async {
    final id = jsonDecode(state)['id'] as String;
    try {
      await post('cancel', id);
    } on DeviceError catch (e) {
      if (e.status != 410) rethrow;
    }
    await update(state, '');
  }

  Future<Map<int?, String>> finish(
    String state,
    Map<String, dynamic> response,
  ) async {
    final request = jsonDecode(state) as Map<String, dynamic>;
    final id = request['id'] as String;
    final number = response['number'] as int;
    final data = <String, dynamic>{...request, 'finishing': true};
    if (request['number'] == null) {
      final ticket = await deviceTicket(credential, id);
      final received = await ticket.open(number, response['packet'] as String);
      try {
        final key = await publicMessagingKey(received.seed);
        if (key != response['key']) {
          throw const DeviceError(
            'Не удалось проверить ключ. Повторите привязку.',
          );
        }
        data['key'] = key;
        data['wrapped'] = await prepareLinkedSeed(credential, received.seed);
        data['names'] = {
          for (final e in received.names.entries)
            e.key?.toString() ?? 'self': e.value,
        };
      } finally {
        received.seed.fillRange(0, received.seed.length, 0);
      }
    } else {
      if (number != request['number']) {
        throw const DeviceError('Номер не совпадает с заявкой.');
      }
      final seed = await accountSeed(credential);
      try {
        data['key'] = await publicMessagingKey(seed);
      } finally {
        seed.fillRange(0, seed.length, 0);
      }
    }
    final staged = await update(state, jsonEncode(data));
    return resume(staged);
  }

  Future<Map<int?, String>> resume(String state) async {
    final data = jsonDecode(state) as Map<String, dynamic>;
    final names = <int?, String>{};
    await withInstallationLock(() async {
      if (await prefs.getString(setupKey) != state) {
        throw const DeviceError('Настройка уже завершена в другой вкладке.');
      }
      await post('finish', data['id'], {'key': data['key']});
      if (data['wrapped'] case final String box) {
        await prefs.setString(linkedKeyName(credential), box);
        for (final e in (data['names'] as Map<String, dynamic>).entries) {
          names[e.key == 'self' ? null : int.parse(e.key)] = e.value as String;
        }
      }
      await clearPreviousSession();
      return '';
    });
    return names;
  }

  Future<void> clearPreviousSession() async {
    final app = await api.initialize();
    await FirebaseAuth.instanceFor(app: app).signOut();
  }
}
