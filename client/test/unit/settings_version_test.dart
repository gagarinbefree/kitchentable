import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/settings.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.iOS,
  ]) {
    testWidgets('settings footer shows the running build on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      const channel = MethodChannel('kitchentable/updates');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'installed');
        return {'name': appBuildName};
      });
      try {
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: SettingsPage())),
        );
        await tester.pumpAndSettle();
        expect(appBuildName, isNotNull);
        if (kIsWeb) {
          expect(
            find.text('Уведомления недоступны в этой сборке.'),
            findsOneWidget,
          );
        }
        final version = find.text('Версия $appBuildName');
        expect(version, findsOneWidget);
        expect(
          tester.getCenter(version).dy,
          greaterThan(tester.getBottomLeft(find.byType(ListView)).dy),
        );
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
  testWidgets('only native Windows reports a partial ZIP replacement offline', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const channel = MethodChannel('kitchentable/updates');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'name': '9.0.555'},
    );
    try {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SettingsPage())),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Версия $appBuildName'), findsOneWidget);
      expect(
        find.textContaining('EXE 9.0.555'),
        kIsWeb ? findsNothing : findsOneWidget,
      );
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
