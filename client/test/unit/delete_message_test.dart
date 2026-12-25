import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/message_edit.dart';
import 'package:kitchentable/message_reactions.dart';
import 'package:kitchentable/spectrum_theme.dart';
import 'package:kitchentable/unread.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import '../support/direct_fake.dart';

class LiveDirect extends DirectFake {
  final notices = StreamController<MessageRemovals>.broadcast();
  @override
  Stream<MessageRemovals> watchRemovals(int owner) => notices.stream;
}

void main() {
  testWidgets('reaction outlines and totals follow the active palette', (
    tester,
  ) async {
    Future<void> check(Appearance theme, Color up, Color down) async {
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [initialAppearanceProvider.overrideWithValue(theme)],
        child: const MyApp(
          home: Scaffold(
            body: Column(children: [
              MessageReactions(id: '1', votes: {}, viewer: 1, mine: false),
              MessageReactions(id: '2', votes: {2: 1, 3: -1}, viewer: 1, mine: true),
            ]),
          ),
        ),
      ));
      for (final icon in [Icons.thumb_up, Icons.thumb_up_outlined]) {
        expect(tester.widget<Icon>(find.byIcon(icon)).color, up);
      }
      for (final icon in [Icons.thumb_down, Icons.thumb_down_outlined]) {
        expect(tester.widget<Icon>(find.byIcon(icon)).color, down);
      }
    }

    await check(const Appearance(active: 'light'), const Color(0xff00cd00), const Color(0xffcd0000));
    for (final palette in [SchemePalette.nord, SchemePalette.dracula]) {
      await check(
        Appearance(
          active: Appearance.customId,
          custom: UserScheme(
            SchemePalette.zxSpectrum.remap(presetColors(false), palette),
            palette: palette,
          ),
        ),
        palette.swatches[4].$1,
        palette.swatches[2].$1,
      );
    }
  });

  testWidgets('only incoming messages allow reactions, updated on both devices', (
    tester,
  ) async {
    final api = LiveDirect()..peers.add(100002);
    addTearDown(api.notices.close);
    const key = '00000000000000000001';
    api.rows.addAll([
      Message(1, 100002, 'Привет', DateTime(2026), recipient: 100001, documentId: key),
      Message(2, 100001, 'Ответ', DateTime(2026), recipient: 100002),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [directTransportProvider.overrideWithValue(api)],
      child: const MyApp(home: ChatPage(peer: 100002)),
    ));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Нравится'), findsOneWidget);
    expect(find.byTooltip('Не нравится'), findsOneWidget);
    await tester.tap(find.byTooltip('Нравится'));
    await tester.pumpAndSettle();
    expect(api.votes.single, (key, null, 1));
    api.notices.add(const MessageRemovals(reactions: {1: 1, 2: -1}));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
    expect(find.byIcon(Icons.thumb_down), findsOneWidget);
    expect(tester.widget<Icon>(find.byIcon(Icons.thumb_up)).color, const Color(0xff00ff00));
    expect(tester.widget<Icon>(find.byIcon(Icons.thumb_down)).color, const Color(0xffff0000));
    await tester.longPress(find.byIcon(Icons.thumb_down));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Абонент 100002'),
      ),
      findsOneWidget,
    );
    expect(api.votes, hasLength(1));
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Не нравится'));
    await tester.pumpAndSettle();
    expect(api.votes.last, (key, null, -1));
    api.notices.add(const MessageRemovals(reactions: {1: -1}));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Убрать дизлайк'));
    await tester.pumpAndSettle();
    expect(api.votes.last, (key, null, 0));
    api.notices.add(const MessageRemovals());
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(find.text('Привет'), findsOneWidget);
    expect(find.text('Ответ'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'edit an older message in place, refresh its quote, and restore the draft',
    (tester) async {
      final api = LiveDirect()..peers.add(100002);
      final time = DateTime(2026);
      api.rows.addAll([
        Message(1, 100001, 'Старый текст', time, recipient: 100002),
        Message(
          2,
          100002,
          'Ответ',
          time.add(const Duration(seconds: 1)),
          recipient: 100001,
          replyTo: '1',
        ),
      ]);
      var saves = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            directTransportProvider.overrideWithValue(api),
            saveEditProvider.overrideWithValue((target, value, link) async {
              expect(target.id, '1');
              expect(target.revision, 0);
              expect(value, 'Новый текст');
              if (++saves == 1) throw const EditConflict();
              api.rows.first = Message(
                1,
                100001,
                value,
                time,
                recipient: 100002,
                revision: 1,
              );
              api.notices.add(const MessageRemovals(edits: {1: 1}));
            }),
          ],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Старый текст'), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'Черновик');
      await tester.tap(find.byTooltip('Действия с сообщением'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Редактировать'));
      await tester.pumpAndSettle();
      expect(find.text('Редактирование сообщения'), findsOneWidget);
      expect(find.byTooltip('Отменить редактирование'), findsOneWidget);
      expect(find.byTooltip('Прикрепить'), findsNothing);
      final send = find.widgetWithText(FilledButton, 'Отправить');
      await tester.enterText(find.byType(TextField), 'Новый текст');
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.textContaining('Откройте его заново'), findsOneWidget);
      expect(find.text('Новый текст'), findsOneWidget);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Новый текст'), findsNWidgets(2));
      expect(find.text('Старый текст'), findsNothing);
      expect(find.textContaining('изменено'), findsOneWidget);
      expect(find.text('Черновик'), findsOneWidget);
      expect(api.recipients, isEmpty);
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(ChatPage)),
        listen: false,
      );
      expect(scope.read(directChatProvider).messages.map((m) => m.id), [1, 2]);
      expect(scope.read(unreadProvider).total, 0);
      await tester.pumpWidget(const SizedBox());
      await api.notices.close();
    },
  );

  testWidgets(
    'only author gets a delete action, cancel keeps the message, remote removal updates the open chat',
    (tester) async {
      final api = LiveDirect()..peers.add(100002);
      api.rows.addAll([
        Message(1, 100001, 'От меня', DateTime(2026), recipient: 100002),
        Message(2, 100002, 'От собеседника', DateTime(2026), recipient: 100001),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [directTransportProvider.overrideWithValue(api)],
          child: const MyApp(home: ChatPage(peer: 100002)),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.notices.hasListener, isTrue);
      final action = find.byTooltip('Действия с сообщением');
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить у всех'));
      await tester.pumpAndSettle();
      expect(api.deleted, [('1', null)]);
      expect(find.text('От меня'), findsNothing);
      expect(action, findsNothing);
      expect(find.text('От собеседника'), findsOneWidget);
      api.notices.add(const MessageRemovals(direct: {1, 2}));
      await tester.pumpAndSettle();
      expect(find.text('От собеседника'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      unawaited(api.notices.close());
    },
  );
}
