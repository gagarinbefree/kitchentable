import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

import 'unread.dart';

Future<String> withInstallationLock(Future<String> Function() load) async {
  final result = await web.window.navigator.locks
      .request(
        'kitchentable-installation',
        ((JSAny? _) => load().then((s) => s.toJS).toJS).toJS,
      )
      .toDart;
  return (result as JSString).toDart;
}

Future<UnreadLedger> loadUnread(SharedPreferencesAsync prefs) async {
  const key = 'direct.unread';
  final ledger = UnreadLedger.decode(await prefs.getString(key));
  ledger.addListener(() {
    unawaited(prefs.setString(key, ledger.encode()));
    unawaited(_badge(ledger.total));
  });
  await _badge(ledger.total);
  return ledger;
}

Future<void> _badge(int count) async {
  final navigator = web.window.navigator;
  if (!navigator.has('setAppBadge') || !navigator.has('clearAppBadge')) return;
  try {
    await (count == 0
            ? navigator.clearAppBadge()
            : navigator.setAppBadge(count))
        .toDart;
  } catch (_) {
    // The browser may require notification permission to display an icon badge.
  }
}

Future<void> emailSupport() async {
  web.window.location.href = 'mailto:gagarinbefree@gmail.com';
}
