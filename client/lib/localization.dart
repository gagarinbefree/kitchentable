import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'appearance.dart' show themePreferencesProvider;
import 'client_platform.dart';
import 'l10n/generated/app_strings.dart';
import 'web_push_stub.dart' if (dart.library.js_interop) 'web_push.dart';

export 'l10n/generated/app_strings.dart' show AppStrings;

const languageKey = 'kitchentable.language';
const russian = Locale('ru');
const english = Locale('en');
final languageNames = {russian: 'Русский', english: 'English'};

Future<Locale> readLanguage(SharedPreferencesAsync prefs) async =>
    await prefs.getString(languageKey) == 'en' ? english : russian;

// Background services and formatters run outside the widget tree. Each
// installation has a single UI isolate and a device-local language.
final russianStrings = lookupAppStrings(russian);
final englishStrings = lookupAppStrings(english);
AppStrings _current = russianStrings;
AppStrings get strings => _current;

extension AppLanguageContext on BuildContext {
  AppStrings get strings =>
      Localizations.of<AppStrings>(this, AppStrings) ?? _current;
}

final initialLanguageProvider = Provider((ref) => russian);
final languageProvider = NotifierProvider<LanguageController, Locale>(
  LanguageController.new,
);

Future<void> syncNativeLanguage(Locale locale) async {
  if (!isAndroidDevice && !isWindowsDesktop) return;
  try {
    await const MethodChannel('kitchentable/language')
        .invokeMethod<void>('select', locale.languageCode);
  } on MissingPluginException {
    // Older desktop runners and widget tests.
  } on PlatformException {
    // The preference is restored and sent again at the next launch.
  }
}

class LanguageController extends Notifier<Locale> {
  @override
  Locale build() {
    final locale = ref.watch(initialLanguageProvider);
    _current = lookupAppStrings(locale);
    ref.onDispose(() => _current = russianStrings);
    return locale;
  }

  Future<void> select(Locale locale) async {
    if (state == locale || !languageNames.containsKey(locale)) return;
    await ref
        .read(themePreferencesProvider)
        .setString(languageKey, locale.languageCode);
    if (!ref.mounted) return;
    _current = lookupAppStrings(locale);
    state = locale;
    unawaited(syncNativeLanguage(locale));
    unawaited(syncWebCalls());
  }
}
