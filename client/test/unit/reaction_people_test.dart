import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/message_reactions.dart';
import 'package:kitchentable/profiles.dart';
import 'package:material_ui/material_ui.dart';

import '../support/direct_fake.dart';

void main() {
  Future<DirectFake> open(
    WidgetTester tester, {
    bool mine = false,
    Map<int, int> votes = const {1: 1, 2: 1, 3: -1, 4: -1},
  }) async {
    final api = DirectFake()..groupNames.addAll({2: 'Саша', 3: 'Миша'});
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          directTransportProvider.overrideWithValue(api),
          initialProfileNamesProvider.overrideWithValue({2: 'Александр'}),
        ],
        child: MyApp(
          home: Scaffold(
            body: Center(
              child: MessageReactions(
                id: 'm',
                group: 'g',
                votes: votes,
                viewer: 1,
                mine: mine,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('hold to see just that reaction, tap to vote as before', (
    tester,
  ) async {
    final api = await open(tester);
    await tester.longPress(find.byIcon(Icons.thumb_up));
    await tester.pumpAndSettle();
    expect(find.text('Вы'), findsOneWidget);
    expect(find.text('Александр'), findsOneWidget);
    expect(find.text('Саша'), findsNothing);
    expect(find.text('Миша'), findsNothing);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.longPress(find.byIcon(Icons.thumb_down_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Миша'), findsOneWidget);
    expect(find.text('Абонент 4'), findsOneWidget);
    expect(find.text('Вы'), findsNothing);
    expect(api.votes, isEmpty);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.thumb_down_outlined));
    await tester.pumpAndSettle();
    expect(api.votes.single, ('m', 'g', -1));
  });

  testWidgets('holding an empty button never adds a reaction', (tester) async {
    final api = await open(tester, votes: const {});
    await tester.longPress(find.byIcon(Icons.thumb_up_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(api.votes, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('own reaction totals open a scrollable list without voting', (
    tester,
  ) async {
    final api = await open(
      tester,
      mine: true,
      votes: {for (var id = 100; id <= 140; id++) id: -1},
    );
    await tester.longPress(find.byIcon(Icons.thumb_down));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Абонент 140'), 150);
    expect(find.text('Абонент 140'), findsOneWidget);
    expect(api.votes, isEmpty);
  });

  testWidgets('Windows mouse hover shows voters and closes on exit', (
    tester,
  ) async {
    final api = await open(tester, mine: true, votes: const {2: 1, 3: -1});
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    Future<void> hover(Offset point) async {
      await mouse.moveTo(point);
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pumpAndSettle();
    }

    await hover(tester.getCenter(find.byIcon(Icons.thumb_up)));
    expect(find.text('Александр'), findsOneWidget);
    expect(find.text('Миша'), findsNothing);
    await hover(tester.getCenter(find.text('Александр')));
    expect(find.text('Александр'), findsOneWidget);
    await hover(tester.getCenter(find.byIcon(Icons.thumb_down)));
    expect(find.text('Миша'), findsOneWidget);
    expect(find.text('Александр'), findsNothing);
    await hover(Offset.zero);
    expect(find.text('Миша'), findsNothing);
    expect(api.votes, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
