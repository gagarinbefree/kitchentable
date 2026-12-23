import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'device_services_android.dart'
    if (dart.library.js_interop) 'device_services_web.dart'
    as platform;

export 'device_services_android.dart'
    if (dart.library.js_interop) 'device_services_web.dart';

const setupKey = 'direct.setup';
Future<String> installationKey(SharedPreferencesAsync prefs) =>
    platform.withInstallationLock(() async {
      const key = 'direct.deviceKey';
      final saved = await prefs.getString(key);
      if (saved != null) return saved;
      final random = Random.secure();
      final value = List.generate(
        32,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await prefs.setString(setupKey, '');
      await prefs.setString(key, value);
      return value;
    });
