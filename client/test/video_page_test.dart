import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import 'support/direct_fake.dart';

class VideoPeer extends DirectFake implements VideoWire {
  @override
  void Function(Map<String, dynamic>)? onVideo;
  final requests = <String>[];

  @override
  Future<Object?> video(String method, List<Object> args) async {
    requests.add(method);
    return null;
  }
}

void main() {
  testWidgets(
    'decline an incoming call, then dial and cancel from the same chat',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final peer = VideoPeer()..peers.add(100002);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(peer)],
          child: const MyApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Абонент 100002'));
      await tester.pumpAndSettle();
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      peer.onVideo!({'id': 'incoming', 'kind': 'ring', 'peer': 100002});
      await tester.pumpAndSettle();
      expect(find.text('Принять'), findsNothing);
      expect(peer.requests, isEmpty);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(find.text('Принять'), findsOneWidget);
      expect(find.byIcon(Icons.cameraswitch_outlined), findsNothing);
      await tester.tap(find.text('Отклонить'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Видеозвонок'), findsOneWidget);
      await tester.tap(find.byTooltip('Видеозвонок'));
      await tester.pumpAndSettle();
      expect(find.text('Вызываем…'), findsOneWidget);
      await tester.tap(find.text('Завершить'));
      await tester.pumpAndSettle();
      expect(peer.requests, ['VideoDecline', 'VideoStart', 'VideoEnd']);
      await tester.tap(find.byTooltip('Голосовой звонок'));
      await tester.pumpAndSettle();
      expect(find.text('Голосовой звонок'), findsOneWidget);
      expect(find.byIcon(Icons.videocam), findsNothing);
      expect(find.byIcon(Icons.cameraswitch_outlined), findsNothing);
      await tester.tap(find.text('Завершить'));
      await tester.pumpAndSettle();
      peer.onVideo!({
        'id': 'audio',
        'kind': 'ring',
        'voice': true,
        'peer': 100002,
      });
      await tester.pumpAndSettle();
      expect(find.text('Входящий голосовой звонок'), findsOneWidget);
      await tester.tap(find.text('Принять'));
      await tester.pumpAndSettle();
      expect(peer.requests.last, 'VideoAccept');
      await tester.tap(find.text('Завершить'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
