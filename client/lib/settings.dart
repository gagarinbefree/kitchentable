import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel, appBuildName;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'appearance.dart';
import 'language_picker.dart';
import 'client_platform.dart';
import 'firebase_transport.dart';
import 'hidden_chats.dart';
import 'device_setup.dart';
import 'scheme_editor.dart';
import 'winter.dart';

import 'update_page.dart' if (dart.library.js_interop) 'web_update_page.dart';
import 'android_calls.dart';
import 'web_push_stub.dart' if (dart.library.js_interop) 'web_push.dart';

class SpectrumStripes extends ConsumerWidget {
  const SpectrumStripes({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Stack(
    clipBehavior: Clip.none,
    children: [
      Transform(
        transform: Matrix4.skewX(-0.35),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final color in const [
              Color(0xFFFF0000),
              Color(0xFFFFFF00),
              Color(0xFF00CD00),
              Color(0xFF00FFFF),
            ])
              SizedBox(width: 7, height: 12, child: ColoredBox(color: color)),
          ],
        ),
      ),
      if (ref.watch(winterSeasonProvider))
        Positioned(
          left: 1,
          top: -15,
          child: Image.asset(
            'web/winter-hat.png',
            width: 29,
            filterQuality: FilterQuality.none,
            excludeFromSemantics: true,
          ),
        ),
    ],
  );
}

// A partial ZIP replacement can leave an older Flutter interface beside a
// newer Windows runner. The embedded build name describes the running UI.
final _windowsExeVersion = FutureProvider<String?>((ref) async {
  const updates = MethodChannel('kitchentable/updates');
  final info = await updates.invokeMapMethod<String, dynamic>('installed');
  return info?['name'] as String?;
});

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final exe = isWindowsDesktop ? ref.watch(_windowsExeVersion).value : null;
    final mismatch = exe != null && exe != appBuildName;
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 300;
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.settings)),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Text(
            mismatch
                ? context.strings.exeMismatch(
                    (appBuildName).toString(),
                    (exe).toString(),
                  )
                : context.strings.version(appBuildName ?? '?'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: mismatch
                  ? theme.colorScheme.error
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      body: SeasonalBody(
        child: ListView(
          padding: EdgeInsets.all(narrow ? 4 : 16),
          children: [
            ListTile(
              leading: const Icon(Icons.system_update),
              title: Text(context.strings.updates),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => const UpdatePage()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.language),
              title: Text(context.strings.appLanguage),
              trailing: Text(languageNames[ref.watch(languageProvider)]!),
              onTap: () => chooseLanguage(context, ref),
            ),
            if (kIsWeb) const WebCallSettings(),
            ListTile(
              leading: const Icon(Icons.visibility_off_outlined),
              title: Text(context.strings.hiddenChats),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const HiddenChatsPage(),
                ),
              ),
            ),
            if (!isWindowsDesktop || FirebaseDirect.configured)
              ListTile(
                leading: const Icon(Icons.devices),
                title: Text(context.strings.linkDeviceDetail),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const DeviceScanner(),
                  ),
                ),
              ),
            if (isAndroidDevice)
              ListTile(
                leading: const Icon(Icons.notifications_active_outlined),
                title: Text(context.strings.incomingCalls),
                subtitle: Text(
                  context.strings.soundAndCallScreenPermissionsOnAndroid,
                ),
                onTap: openAndroidCallSettings,
              ),
            for (final choice in [
              (id: 'light', name: context.strings.light, custom: null),
              (id: 'dark', name: context.strings.black, custom: null),
              if (appearance.custom case final s?)
                (id: Appearance.customId, name: s.name, custom: s),
            ])
              ListTile(
                contentPadding: narrow ? EdgeInsets.zero : null,
                horizontalTitleGap: narrow ? 8 : null,
                minLeadingWidth: narrow ? 24 : null,
                leading: Icon(
                  choice.id == appearance.active
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                ),
                selected: choice.id == appearance.active,
                title: Text(choice.name),
                onTap: () async {
                  try {
                    await ref
                        .read(appearanceProvider.notifier)
                        .select(choice.id);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(context.strings.appearanceSaveError),
                        ),
                      );
                    }
                  }
                },
                trailing: choice.custom == null
                    ? null
                    : IconButton(
                        tooltip: context.strings.editTheme,
                        icon: const Icon(Icons.more_vert),
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                SchemeEditor(existing: choice.custom),
                          ),
                        ),
                      ),
              ),
            if (appearance.custom == null)
              ListTile(
                leading: const Icon(Icons.palette_outlined),
                title: Text(context.strings.createTheme),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const SchemeEditor()),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
