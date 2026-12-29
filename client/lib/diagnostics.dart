import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'client_platform.dart';
import 'room_transport.dart';

enum Incident {
  uiStalled,
  uiRecovered,
  flutterError,
  unhandled,
  transactionSlow,
  transactionFailed,
  connectFailed,
  sendFailed,
  callFailed,
  downloadFailed,
}

final diagnostics = DiagnosticBuffer();

extension MonitoredFirestore on FirebaseFirestore {
  Future<T> monitoredTransaction<T>(Future<T> Function(Transaction) action) =>
      diagnostics.transaction(() => runTransaction<T>(action));
}

class DiagnosticBuffer {
  final _queue = <Map<String, Object>>[];
  final _last = <Incident, int>{};
  final _clock = Stopwatch()..start();

  void add(Incident code, {Object? error, int durationMs = 0}) {
    final now = _clock.elapsedMilliseconds;
    if (now - (_last[code] ?? -60000) < 60000) return;
    _last[code] = now;
    if (_queue.length >= 24) _queue.removeAt(0);
    // Only classify errors. Never stringify exceptions or collect user data.
    final kind = switch (error) {
      null => 'none',
      TimeoutException() => 'timeout',
      FirebaseException(code: 'permission-denied') => 'permission',
      FirebaseException(code: 'unavailable') ||
      http.ClientException() => 'network',
      FirebaseException() => 'firebase',
      FormatException() => 'format',
      StateError() => 'state',
      PlatformException() => 'platform',
      _ => 'other',
    };
    _queue.add({
      'platform': kIsWeb
          ? 'web'
          : isWindowsDesktop
          ? 'windows'
          : 'android',
      'version':
          RegExp(r'^\d+\.\d+\.\d+').stringMatch(appBuildName ?? '') ?? '0.0.0',
      'code': code.name,
      'kind': kind,
      'durationMs': durationMs.clamp(0, 86400000),
    });
  }

  List<Map<String, Object>> batch() => _queue.take(5).toList();
  void sent(List<Map<String, Object>> items) =>
      _queue.removeWhere(items.contains);

  Future<T> transaction<T>(
    Future<T> Function() run, {
    Duration threshold = const Duration(seconds: 5),
  }) async {
    final watch = Stopwatch()..start();
    final timer = Timer(
      threshold,
      () =>
          add(Incident.transactionSlow, durationMs: watch.elapsedMilliseconds),
    );
    try {
      return await run();
    } catch (error) {
      add(
        Incident.transactionFailed,
        error: error,
        durationMs: watch.elapsedMilliseconds,
      );
      rethrow;
    } finally {
      timer.cancel();
    }
  }

  static const _channel = MethodChannel('kitchentable/diagnostics');
  Future<Map<String, String>> Function()? headers;
  bool _sending = false;

  void start() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      add(Incident.flutterError, error: details.exception);
      previous?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final handler = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      add(Incident.unhandled, error: error);
      return handler?.call(error, stack) ?? false;
    };
    Timer.periodic(const Duration(seconds: 30), (_) => unawaited(flush()));
  }

  Future<void> flush() async {
    final authenticate = headers;
    if (_sending || authenticate == null) return;
    _sending = true;
    try {
      final stall = isWindowsDesktop
          ? await _channel.invokeMethod<int>('stall') ?? 0
          : 0;
      final status = stall < 0 ? Incident.uiRecovered : Incident.uiStalled;
      if (stall != 0) add(status, durationMs: stall.abs());
      final items = batch();
      if (items.isEmpty) return;
      final response = await http
          .post(
            Uri.parse('$chatServer/photos/diagnostics'),
            headers: {
              ...await authenticate(),
              'Content-Type': 'application/json',
            },
            body: jsonEncode(items),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 204) return;
      sent(items);
      if (stall != 0 &&
          items.any(
            (i) =>
                i['code'] == status.name &&
                i['durationMs'] == stall.abs().clamp(0, 86400000),
          )) {
        await _channel.invokeMethod<void>('ack', stall);
      }
    } catch (_) {
      // A diagnostics failure must not become another incident.
    } finally {
      _sending = false;
    }
  }
}
