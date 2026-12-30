import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/device_services.dart';
import 'package:kitchentable/device_setup.dart';
import 'package:kitchentable/firebase_transport.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/profiles.dart';

import '../support/device_preferences.dart';

class _Firestore extends Fake implements FirebaseFirestore {
  Settings _settings = const Settings(host: 'localhost:8080', sslEnabled: false);
  int changes = 0;
  @override
  Settings get settings => _settings;
  @override
  set settings(Settings next) {
    changes++;
    _settings = next;
  }
}

class _ColdDesktop extends FirebaseDirect {
  _ColdDesktop() : super('test-credential');
  final ready = Completer<String>();

  @override
  Future<String?> fetchAppCheckToken() => ready.future;
}

void main() {
  test('Windows skips LevelDB on startup without reconfiguring on reconnect', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = _Firestore();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FirebaseDirect.configureCache(db);
    expect(db.changes, 0);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    FirebaseDirect.configureCache(db);
    FirebaseDirect.configureCache(db);
    expect(db.changes, 1);
    expect(db.settings.persistenceEnabled, isFalse);
    expect(db.settings.host, 'localhost:8080');
    expect(db.settings.sslEnabled, isFalse);
  });
  testWidgets('a slow first App Check can finish after 36 seconds on Windows', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final desktop = _ColdDesktop();
      final headers = desktop.apiHeaders();
      await tester.pump(const Duration(seconds: 36));
      desktop.ready.complete('verified');
      await tester.pump();
      expect((await headers)['X-Firebase-AppCheck'], 'verified');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
  testWidgets(
    'Windows with Firebase offers device linking before any sign-in',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final prefs = DevicePreferences();
        await installationKey(prefs);
        expect(startupHome(null, configured: true), isNull);
        final home = startupHome(
          await prefs.getString(setupKey),
          configured: true,
        );
        expect(home, isA<DeviceSetup>());
        await tester.pumpWidget(ProviderScope(child: MyApp(home: home)));
        await tester.pumpAndSettle();
        expect(find.text('Войти по QR-коду'), findsOneWidget);
        expect(find.byTooltip('Обновления'), findsOneWidget);
        expect(find.text('Получить новый номер'), findsNothing);
        expect(find.text('Восстановить номер'), findsNothing);
        expect(await prefs.getString(setupKey), '');
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
  test('desktop requires the Firebase project and a web app id', () {
    expect(
      FirebaseDirect.desktopConfigured('project', '1:2:web:abc', 'key', '2'),
      isTrue,
    );
    expect(
      FirebaseDirect.desktopConfigured(
        'project',
        '1:2:android:abc',
        'key',
        '2',
      ),
      isFalse,
    );
    expect(
      FirebaseDirect.desktopConfigured('', '1:2:web:abc', 'key', '2'),
      isFalse,
    );
    expect(
      FirebaseDirect.desktopConfigured('project', '1:2:web:abc', 'key', '3'),
      isFalse,
    );
  });
  testWidgets(
    'Windows opens the inbox offline and can save the theme without Android services',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final prefs = DevicePreferences();
        expect((await loadUnread(prefs)).total, 0);
        final credential = await installationKey(prefs);
        expect(await prefs.getString(setupKey), '');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              themePreferencesProvider.overrideWithValue(prefs),
              profilePreferencesProvider.overrideWithValue(prefs),
              credentialProvider.overrideWithValue(credential),
            ],
            child: MyApp(
              home: startupHome(
                await prefs.getString(setupKey),
                configured: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Абоненты'), findsOneWidget);
        expect(find.text('Открыть веб-версию'), findsOneWidget);
        expect(find.text('Получить новый номер'), findsNothing);
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(MyApp)),
        );
        expect(
          scope.read(directChatProvider).connection,
          Connection.unconfigured,
        );
        await tester.tap(find.byTooltip('Настройки'));
        await tester.pumpAndSettle();
        expect(find.text('Обновления'), findsOneWidget);
        for (final title in [
          'Входящие звонки',
          'Подключить устройство',
        ]) {
          expect(find.text(title), findsNothing);
        }
        await tester.tap(find.text('Светлая'));
        await tester.pumpAndSettle();
        expect((await readAppearance(prefs)).isLight, isTrue);
        expect(await prefs.getString(setupKey), '');
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
