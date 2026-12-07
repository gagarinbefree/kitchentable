import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/message_bubble.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final mine in [false, true]) {
    testWidgets('photo with mine=$mine has its label and no frame', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            photoBytesProvider('photo').overrideWith((_) async => null),
            photoSyncProvider.overrideWithValue(null),
            photoReceiptProvider('photo')
                .overrideWith((_) => const Stream.empty()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: MessageBubble(
                text: '',
                author: 'Анна',
                time: DateTime(2026, 12, 7, 10, 45),
                mine: mine,
                photoId: 'photo',
                status: null,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Анна · 10:45'), findsOneWidget);
      final wrapper = tester.widget<Container>(
        find
            .ancestor(
              of: find.byType(PhotoTile),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(wrapper.decoration, isNull);
      expect(wrapper.padding, EdgeInsets.zero);
    });
  }
}
