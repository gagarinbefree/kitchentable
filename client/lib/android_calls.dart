import 'dart:async';

import 'package:flutter/services.dart';

const _channel = MethodChannel('kitchentable/calls');

Future<bool> setVoiceService(bool running) async {
  try {
    return await _channel.invokeMethod<bool>('voiceService', running) ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

Future<void> registerAndroidCalls() async {
  try {
    await _channel.invokeMethod<void>('register');
  } on MissingPluginException {
    // Android only; unit tests have no native service.
  } on PlatformException {
    // Messaging remains available while push registration is retried on reconnect.
  }
}

class AndroidCallActions {
  AndroidCallActions(this.open);
  final void Function(String id, bool answer) open;
  bool _closed = false;
  Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'callAction') _handle(call.arguments);
    });
    try {
      _handle(await _channel.invokeMethod<Object?>('takeAction'));
    } on MissingPluginException {
      /* No Android in unit tests. */
    } on PlatformException {
      /* A later activity intent can deliver the action. */
    }
  }

  void _handle(Object? value) {
    if (_closed || value is! Map) return;
    final id = value['id'];
    if (id is String && RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) {
      open(id, value['answer'] == true);
    }
  }

  void dispose() {
    _closed = true;
    _channel.setMethodCallHandler(null);
  }
}

Future<void> openAndroidCallSettings() async {
  try {
    await _channel.invokeMethod<void>('settings');
  } on MissingPluginException {
    /* Android only. */
  } on PlatformException {
    /* Device may not expose this settings screen. */
  }
}
