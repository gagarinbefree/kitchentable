import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/inbox_list.dart';
import 'package:kitchentable/profiles.dart';
import 'package:material_ui/material_ui.dart';

import '../support/device_preferences.dart';

void main() {
  testWidgets('scroll keeps order and delayed groups return to their slots', (
    tester,
  ) async {
    final prefs = DevicePreferences();
    final items = ValueNotifier([for (var i = 1; i <= 30; i++) 'chat:$i']);
    addTearDown(items.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          initialInboxOrderProvider.overrideWithValue([
            'chat:2',
            'group:1',
            'chat:1',
          ]),
          profilePreferencesProvider.overrideWithValue(prefs),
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
    expect(prefs.values, isEmpty);
  });
}
