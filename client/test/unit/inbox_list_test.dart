import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/inbox_list.dart';
import 'package:kitchentable/inbox_pins.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('activity sorts only unpinned rows and empty chats stay last', () {
    const ids = ['group:a', 'chat:1', 'chat:2', 'group:b', 'chat:3'];
    const pins = ['chat:2', 'group:later', 'group:a'];
    final activity = {'chat:1': 40, 'group:b': 60, 'group:a': 90};
    expect(inboxOrder(ids, pins, activity), [
      'chat:2',
      'group:a',
      'group:b',
      'chat:1',
      'chat:3',
    ]);
    activity['chat:1'] = 100;
    expect(inboxOrder(ids, pins, activity), [
      'chat:2',
      'group:a',
      'chat:1',
      'group:b',
      'chat:3',
    ]);
  });

  testWidgets('scroll keeps order and delayed groups return to their slots', (
    tester,
  ) async {
    final items = ValueNotifier([for (var i = 1; i <= 30; i++) 'chat:$i']);
    addTearDown(items.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inboxPinsProvider.overrideWithValue(['chat:2', 'group:1', 'chat:1']),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: items,
              builder: (_, ids, _) => InboxList(
                ids: ids,
                itemBuilder: (_, i) => ListTile(title: Text(ids[i])),
              ),
            ),
          ),
        ),
      ),
    );
    double y(String id) => tester.getCenter(find.text(id)).dy;
    expect(y('chat:2'), lessThan(y('chat:1')));
    items.value = ['group:1', ...items.value];
    await tester.pumpAndSettle();
    expect(y('chat:2'), lessThan(y('group:1')));
    expect(y('group:1'), lessThan(y('chat:1')));
    final before = y('chat:6');
    await tester.drag(find.text('chat:6'), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(y('chat:6'), lessThan(before));
  });
}
