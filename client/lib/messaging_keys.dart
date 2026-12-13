import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'messaging_seed_android.dart'
    if (dart.library.js_interop) 'messaging_seed_web.dart'
    as platform;

/// One X25519 identity per installation. The caller must destroy the returned
/// key pair after use. The installation credential is never used as key material.
Future<SimpleKeyPair> openMessagingKey(
  String credential, {
  Future<Uint8List> Function(String id) loadSeed = platform.loadMessagingSeed,
}) async {
  final id = sha256
      .convert(utf8.encode('kitchentable/x25519/v1/$credential'))
      .toString();
  final seed = await loadSeed(id);
  try {
    if (seed.length != 32) throw StateError('Invalid messaging seed');
    return await X25519().newKeyPairFromSeed(seed);
  } finally {
    seed.fillRange(0, seed.length, 0);
  }
}

// This stage only provisions local keys. A device storage error must not
// block the existing app. Encryption must use openMessagingKey directly.
Future<void> prepareMessagingKey(String credential) async {
  try {
    final key = await openMessagingKey(credential);
    key.destroy();
  } catch (_) {
    debugPrint('Messaging key unavailable. Will retry on next launch.');
  }
}
