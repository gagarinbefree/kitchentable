import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/chat_history_list.dart';
import 'package:kitchentable/call_history.dart';
import 'package:kitchentable/groups.dart';
import 'package:kitchentable/localization.dart';
import 'package:kitchentable/offline.dart';
import 'package:kitchentable/main.dart';
import 'package:kitchentable/settings.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:material_ui/material_ui.dart';

import '../support/device_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Russian and English catalogs have the same placeholders and keys', () {
    Map<String, dynamic> catalog(String code) {
      final values = jsonDecode(
        File('lib/l10n/app_$code.arb').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(values['@@locale'], code);
      return values..removeWhere((key, _) => key.startsWith('@'));
    }

    final ru = catalog('ru'), en = catalog('en');
    expect(en.keys.toSet(), ru.keys.toSet());
    Set<String> arguments(String value) =>
        RegExp(r'\{(\w+)\}').allMatches(value).map((m) => m[1]!).toSet();
    for (final key in ru.keys) {
      expect((en[key] as String).trim(), isNotEmpty, reason: key);
      expect((ru[key] as String).trim(), isNotEmpty, reason: key);
      expect(arguments(en[key]), arguments(ru[key]), reason: key);
    }
  });

  test('unknown preferences use Russian', () async {
    final prefs = DevicePreferences();
    await prefs.setString(languageKey, 'fr');
    expect(await readLanguage(prefs), russian);
  });

  test(
    'only system events, default labels and translated releases change',
    () async {
      final prefs = DevicePreferences();
      final container = ProviderContainer(
        overrides: [themePreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      final language = container.read(languageProvider.notifier);
      final post = <String, dynamic>{
        'id': '1',
        'sender': 100001,
        'author': 'Юра Админ',
        'body': 'Обновите приложение.',
        'bodyEn': 'Update the app.',
        'joined': false,
        'revision': 0,
        'encrypted': false,
        'votes': <String, int>{},
      };
      final cached = decodePost(encodePost(decodePost(post)));
      final joined = decodePost({...post, 'joined': true, 'body': 'Вступил'});
      expect(joined.displayBody, 'Вступил');
      final call = CallEntry(DateTime(2026), false, strings.missed);
      expect(cached.displayBody, post['body']);
      await language.select(english);
      expect(cached.displayBody, post['bodyEn']);
      expect(decodePost({...post, 'revision': 1}).displayBody, post['body']);
      expect(joined.displayBody, 'Invitation accepted');
      expect(decodePost({...post}..remove('bodyEn')).displayBody, post['body']);
      expect(call.result, englishStrings.missed);
      expect(groupLabel(newsGroupId, 'Новости'), 'News');
      expect(groupLabel('ordinary', 'Новости'), 'Новости');
      expect(groupLabel(newsGroupId, 'Команда'), 'Команда');
      expect(memberLabel(100002, 'Абонент 100002'), 'Contact 100002');
      expect(memberLabel(100002, 'Лена'), 'Лена');
      final now = DateTime(2026);
      expect(Message(1, 1, 'Фото', now, recipient: 2).displayText, 'Фото');
      expect(
        Message(2, 1, 'Фото', now, recipient: 2, photoId: 'id').displayText,
        'Photo',
      );
      expect(
        Message(3, 1, 'Ссылка', now, recipient: 2, linkId: 'id').displayText,
        'Link',
      );
      expect(
        Message(
          4,
          1,
          'Моя ссылка',
          now,
          recipient: 2,
          linkId: 'id',
        ).displayText,
        'Моя ссылка',
      );
      expect(
        decodePost(
          {...post}
            ..remove('bodyEn')
            ..addAll({'photo': 'id', 'body': 'Фото'}),
        ).displayBody,
        'Photo',
      );
      await language.select(russian);
      expect(cached.displayBody, post['body']);
      expect(call.result, russianStrings.missed);
    },
  );

  testWidgets(
    'language defaults to Russian, changes live and persists locally',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final prefs = DevicePreferences();
      Future<void> start() async {
        final language = await readLanguage(prefs);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              themePreferencesProvider.overrideWithValue(prefs),
              initialLanguageProvider.overrideWithValue(language),
            ],
            child: const MyApp(home: SettingsPage()),
          ),
        );
        await tester.pumpAndSettle();
      }

      await start();
      expect(find.text('Настройки'), findsOneWidget);
      expect(find.text('Русский'), findsOneWidget);
      await tester.tap(find.text('Язык приложения'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Hidden chats'), findsOneWidget);
      expect(find.text('Updates'), findsOneWidget);
      expect(
        chatDayLabel(DateTime(2026, 1, 1), DateTime(2026, 1, 2)),
        'Yesterday',
      );
      expect(
        chatDayLabel(DateTime(2025, 1, 1), DateTime(2026, 1, 3)),
        'January 1, 2025',
      );
      expect((await readLanguage(DevicePreferences())).languageCode, 'ru');
      await tester.pumpWidget(const SizedBox.shrink());
      await start();
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.text('App language'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Русский'));
      await tester.pumpAndSettle();
      expect(find.text('Настройки'), findsOneWidget);
      expect((await readLanguage(prefs)).languageCode, 'ru');
    },
  );
}
