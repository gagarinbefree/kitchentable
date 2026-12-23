import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'client_platform.dart';
import 'unread.dart';

Future<String> withInstallationLock(Future<String> Function() load) => load();

Future<UnreadLedger> loadUnread(SharedPreferencesAsync prefs) async {
  if (isAndroidDevice) return loadAndroidUnread();
  const key = 'direct.unread';
  final ledger = UnreadLedger.decode(await prefs.getString(key));
  ledger.addListener(() => prefs.setString(key, ledger.encode()));
  return ledger;
}

Future<void> emailSupport() =>
    const MethodChannel('kitchentable/support').invokeMethod<void>('email');
