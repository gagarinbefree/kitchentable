import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/web_update_view.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final width in [360.0, 1024.0]) {
    testWidgets('web update waits for consent at width $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 740);
      addTearDown(tester.view.reset);
      var reloads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => WebUpdateView(
                      installed: '1.0.1',
                      checkVersion: () async => '1.0.2',
                      apply: () => reloads++,
                    ),
                  ),
                ),
                child: const Text('Настройки'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Доступна версия 1.0.2'), findsOneWidget);
      expect(
        tester.getSize(find.byType(ListView)).width,
        lessThanOrEqualTo(520),
      );
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(reloads, 0);
      await tester.tap(find.text('Настройки'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Обновить'));
      expect(reloads, 1);
    });
  }
}
