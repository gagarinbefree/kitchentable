import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'unread.dart';

Future<String> withInstallationLock(Future<String> Function() load) => load();

Future<UnreadLedger> loadUnread(SharedPreferencesAsync prefs) =>
    loadAndroidUnread();

Future<void> emailSupport() =>
    const MethodChannel('kitchentable/support').invokeMethod<void>('email');
