@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import 'support/direct_fake.dart';

class _Peer extends DirectFake implements VideoWire {
  @override
  void Function(Map<String, dynamic>)? onVideo;
  final requests = <String>[];
  bool voice = true;

  @override
  Future<Object?> video(String method, List<Object> args) async {
    requests.add(method);
    if (method == 'VideoReady') {
      onVideo!({
        'id': 'ring-$voice',
        'kind': 'ring',
        'peer': 100002,
        'voice': voice,
      });
    }
    return null;
  }
}

void main() {
  testWidgets('PWA checks on resume and worker wake, then waits for consent', (
    tester,
  ) async {
    final peer = _Peer()..peers.add(100002);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [directTransportProvider.overrideWithValue(peer)],
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();
    void wake() {
      web.window.navigator.serviceWorker.dispatchEvent(
        web.MessageEvent(
          'message',
          web.MessageEventInit(data: {'type': 'incoming-call'}.jsify()),
        ),
      );
    }

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    wake();
    expect(peer.requests, isEmpty);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Входящий голосовой звонок'), findsOneWidget);
    expect(find.text('Принять'), findsOneWidget);
    expect(peer.requests, ['VideoReady']);
    await tester.tap(find.text('Отклонить'));
    await tester.pumpAndSettle();
    peer.voice = false;
    wake();
    await tester.pumpAndSettle();
    expect(find.text('Принять'), findsOneWidget);
    expect(find.text('Отклонить'), findsOneWidget);
    expect(peer.requests, ['VideoReady', 'VideoDecline', 'VideoReady']);
    await tester.tap(find.text('Отклонить'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    wake();
    expect(peer.requests.last, 'VideoDecline');
  });
}
