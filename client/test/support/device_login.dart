import 'dart:convert';
import 'dart:math';

import 'package:kitchentable/device_access.dart';
import 'package:kitchentable/device_link.dart';
import 'package:kitchentable/device_services.dart';
import 'package:kitchentable/firebase_transport.dart';
import 'package:kitchentable/messaging_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LocalAccess extends DeviceAccess {
  _LocalAccess(super.api, super.prefs);
  String? acceptedKey;
  @override
  Future<Map<String, dynamic>> post(
    String path,
    String id, [
    Map<String, dynamic> fields = const {},
  ]) async {
    if (path != 'finish') throw StateError(path);
    acceptedKey = fields['key'] as String;
    return {};
  }

  @override
  Future<void> clearPreviousSession() async {}
}

// Isolated test profiles only. Use platform key storage and the normal finish flow.
Future<void> verifyDeviceLogin() async {
  final prefs = SharedPreferencesAsync();
  final prior = await prefs.getString(setupKey);
  if (prior != null) throw StateError('Expected an empty profile');
  final random = Random.secure();
  String installation() => List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final source = installation();
  final target = installation();
  final access = _LocalAccess(FirebaseDirect(target), prefs);
  await prefs.setString(setupKey, '');
  try {
    final state = await access.start(null);
    final ticket = await deviceTicket(target, jsonDecode(state)['id']);
    final scanned = DeviceTicket.parse(ticket.code)!;
    final seed = await accountSeed(source);
    final key = await publicMessagingKey(seed);
    final packet = await scanned.seal(123456, seed, {
      null: 'Тест',
      123457: 'Контакт',
    });
    final names = await access.finish(state, {
      'number': 123456,
      'key': key,
      'packet': packet,
    });
    final staged = await prefs.getString(setupKey);
    if (staged == null || jsonDecode(staged)['id'] != ticket.id) {
      throw StateError('Missing pending login');
    }
    await access.update(staged, null);
    if (names[null] != 'Тест' ||
        names[123457] != 'Контакт' ||
        access.acceptedKey != key ||
        await publicMessagingKey(await accountSeed(target)) != key ||
        await prefs.getString(setupKey) != null) {
      throw StateError('Device login failed');
    }
  } finally {
    await prefs.remove(linkedKeyName(target));
    await prefs.remove(setupKey);
  }
}
