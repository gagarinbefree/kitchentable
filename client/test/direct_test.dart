import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/room_transport.dart';

import 'support/direct_fake.dart';

void main() {
  testWidgets('resume fetches personal messages missed in the background', (
    tester,
  ) async {
    final direct = DirectFake();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [directTransportProvider.overrideWithValue(direct)],
        child: const MyApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pumpAndSettle();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    direct.peers.add(100002);
    direct.rows.add(
      Message(
        1,
        100002,
        'Пока приложение свёрнуто',
        DateTime(2026),
        recipient: 100001,
      ),
    );
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(find.text('Пока приложение свёрнуто'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'start a personal dialogue and receive a separate incoming conversation',
    (tester) async {
      final direct = DirectFake();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(direct)],
          child: const MyApp(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('Мой номер: 100001'), findsOneWidget);
      expect(find.text('Номер абонента'), findsNothing);
      expect(find.text('Общий чат'), findsNothing);
      expect(find.text('Избранное'), findsOneWidget);
      expect(find.text('Добавить абонента'), findsNothing);
      await tester.tap(find.byTooltip('Меню'));
      await tester.pumpAndSettle();
      expect(find.text('Создать группу'), findsOneWidget);
      expect(find.byIcon(Icons.person_add_outlined), findsOneWidget);
      await tester.tap(find.text('Добавить абонента'));
      await tester.pumpAndSettle();
      expect(find.text('Добавить по номеру'), findsOneWidget);
      expect(find.text('Сканировать QR'), findsOneWidget);
      direct.peers.add(100002);
      direct.changed();
      await tester.pumpAndSettle();
      expect(find.text('Абоненты'), findsOneWidget);
      expect(find.text('Абонент 100002'), findsOneWidget);
      expect(direct.rows, isEmpty);
      await tester.tap(find.text('Абонент 100002'));
      await tester.pumpAndSettle();
      expect(find.text('Абонент 100002'), findsOneWidget);
      final button = find.descendant(
        of: find.widgetWithText(FilledButton, 'Отправить'),
        matching: find.byType(Material),
      );
      void expectAlignedComposer() {
        final outline = InputDecorator.containerOf(
          tester.element(find.byType(EditableText)),
        )!;
        final bounds = outline.localToGlobal(Offset.zero) & outline.size;
        final send = tester.getRect(button);
        final paperclip = tester.getRect(
          find.widgetWithIcon(IconButton, Icons.attach_file),
        );
        final camera = tester.getRect(
          find.widgetWithIcon(IconButton, Icons.video_camera_front_outlined),
        );
        expect(bounds.bottom, lessThan(send.top));
        expect(bounds.left, closeTo(paperclip.left, 0.01));
        expect(bounds.right, closeTo(send.right, 0.01));
        expect(paperclip.right, lessThanOrEqualTo(camera.left));
        expect(camera.right, lessThan(send.left));
        expect(camera.center.dy, closeTo(send.center.dy, 0.01));
      }

      expectAlignedComposer();
      await tester.enterText(
        find.byType(TextField),
        'Первая строка\nВторая строка',
      );
      await tester.pumpAndSettle();
      expectAlignedComposer();
      await tester.enterText(
        find.byWidgetPredicate((w) => w is EditableText && !w.readOnly),
        'Только тебе',
      );
      await tester.pump();
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      expect(direct.recipients, [100002]);
      direct.peers.add(100003);
      direct.rows.add(
        Message(
          2,
          100003,
          'Другая переписка',
          DateTime(2026),
          recipient: 100001,
        ),
      );
      direct.changed();
      await tester.pumpAndSettle();
      expect(find.text('Другая переписка'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Абонент 100003'));
      await tester.pumpAndSettle();
      expect(find.text('Другая переписка'), findsOneWidget);
      expect(find.text('Только тебе'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
