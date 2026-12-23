import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' hide Hmac;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_link.dart';

import 'messaging_seed_android.dart'
    if (dart.library.js_interop) 'messaging_seed_web.dart'
    as platform;

String _id(String purpose, String credential) => sha256
    .convert(utf8.encode('kitchentable/$purpose/v1/$credential'))
    .toString();

Future<DeviceTicket> deviceTicket(String credential, String id) async {
  final secret = await platform.loadMessagingSeed(
    _id('device-ticket', credential),
  );
  try {
    return DeviceTicket(
      id,
      Uint8List.fromList(Hmac(sha256, secret).convert(utf8.encode(id)).bytes),
    );
  } finally {
    secret.fillRange(0, secret.length, 0);
  }
}

Future<String> publicMessagingKey(Uint8List seed) async {
  final pair = await X25519().newKeyPairFromSeed(Uint8List.fromList(seed));
  try {
    return base64Encode((await pair.extractPublicKey()).bytes);
  } finally {
    pair.destroy();
  }
}

Future<String> prepareLinkedSeed(String credential, Uint8List seed) async {
  final wrapping = await platform.loadMessagingSeed(
    _id('device-storage', credential),
  );
  try {
    return await wrapAccountSeed(seed, wrapping);
  } finally {
    wrapping.fillRange(0, wrapping.length, 0);
  }
}

String linkedKeyName(String credential) =>
    'linked.${_id("x25519", credential)}';
Future<Uint8List> accountSeed(String credential) async {
  final box = await SharedPreferencesAsync().getString(
    linkedKeyName(credential),
  );
  if (box == null) return platform.loadMessagingSeed(_id('x25519', credential));
  final wrapping = await platform.loadMessagingSeed(
    _id('device-storage', credential),
  );
  try {
    return await unwrapAccountSeed(box, wrapping);
  } finally {
    wrapping.fillRange(0, wrapping.length, 0);
  }
}

/// One X25519 identity per subscriber. The caller must destroy the returned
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
