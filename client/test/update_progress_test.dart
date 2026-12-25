import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kitchentable/update_page.dart';
import 'package:kitchentable/updates.dart';
import 'package:material_ui/material_ui.dart';

class _PendingUpdate extends AppUpdates {
  final done = Completer<String>();
  late void Function(double) report;

  @override
  Future<String> install(
    AppRelease release,
    http.Client client,
    void Function(double) progress,
    bool Function() active,
  ) {
    report = progress;
    return done.future;
  }
}

void main() {
  testWidgets('shows download progress and verification', (tester) async {
    final updates = _PendingUpdate();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [updatesProvider.overrideWithValue(updates)],
        child: MaterialApp(
          home: UpdatePage(
            initial: (
              installed: '1.0.9',
              available: AppRelease(10, '1.0.10', 100, 'a' * 64),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Установить'));
    await tester.pump();
    expect(find.text('Загрузка обновления: 0%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0,
    );
    updates.report(0.42);
    await tester.pump();
    final sweep = find.byKey(const ValueKey('progress-sweep'));
    final start = tester.getCenter(sweep);
    await tester.pump(const Duration(milliseconds: 320));
    expect(tester.getCenter(sweep).dx, greaterThan(start.dx));
    expect(find.text('Загрузка обновления: 42%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.42,
    );
    updates.report(1);
    await tester.pump();
    expect(find.text('Проверяем обновление…'), findsOneWidget);
    updates.done.complete('installer');
    await tester.pumpAndSettle();
  });
}
