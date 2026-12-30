import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'activity_bar.dart';
import 'updates.dart';

Future<void> offerUpdate(BuildContext context, WidgetRef ref) async {
  try {
    final check = await ref.read(updatesProvider).check();
    if (context.mounted &&
        check.available != null &&
        ModalRoute.of(context)?.isCurrent == true) {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => UpdatePage(initial: check)),
      );
    }
  } on Exception {
    // The messenger can start offline. Manual checks show a retry action.
  }
}

class UpdatePage extends ConsumerStatefulWidget {
  const UpdatePage({this.initial, super.key});
  final UpdateCheck? initial;
  @override
  ConsumerState<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends ConsumerState<UpdatePage> {
  UpdateCheck? _check;
  String? _message;
  bool _busy = false;
  double _progress = 0;
  http.Client? _client;

  @override
  void initState() {
    super.initState();
    _check = widget.initial;
    if (_check == null) _refresh();
  }

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  bool get _active => mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<void> _refresh() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await ref.read(updatesProvider).check();
      if (mounted) setState(() => _check = result);
    } on Exception {
      if (mounted) {
        setState(
          () => _message = strings.couldNotCheckForUpdatesCheckYourConnection,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install(AppRelease release) async {
    final client = http.Client();
    _client = client;
    setState(() {
      _message = null;
      _busy = true;
      _progress = 0;
    });
    try {
      final result = await ref.read(updatesProvider).install(release, client, (
        value,
      ) {
        if (mounted && (value * 100).floor() != (_progress * 100).floor()) {
          setState(() => _progress = value);
        }
      }, () => _active);
      if (mounted && result == 'permission') {
        setState(
          () => _message =
              strings.allowInstallsFromKitchentableInAndroidSettingsThen,
        );
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () => _message = error.message ?? strings.couldNotOpenTheInstaller,
        );
      }
    } on Exception {
      if (mounted) {
        setState(() => _message = strings.couldNotDownloadOrVerifyTheUpdateTry);
      }
    } finally {
      client.close();
      if (mounted) {
        setState(() {
          _client = null;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = _check?.available;
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.updates)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_check != null)
              Text(context.strings.installedVersion(_check!.installed)),
            if (release != null) ...[
              const SizedBox(height: 8),
              Text(
                context.strings.availableVersion(release.version),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                context.strings.downloadSize(
                  release.windows ? "ZIP" : "APK",
                  (release.size / 1048576).toStringAsFixed(1),
                ),
              ),
              if (release.windows)
                Text(context.strings.kitchentableWillRestartAfterInstallation),
            ] else if (_check != null)
              Text(context.strings.youHaveTheLatestVersion),
            if (_busy)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _client == null
                          ? context.strings.checkingForUpdates
                          : _progress >= 1
                          ? context.strings.checkingUpdate
                          : context.strings.downloadPercent(
                              (_progress * 100).floor(),
                            ),
                    ),
                    const SizedBox(height: 8),
                    ActivityBar(value: _client == null ? null : _progress),
                  ],
                ),
              ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(_message!),
              ),
            const SizedBox(height: 16),
            if (release != null)
              FilledButton(
                onPressed: _busy ? null : () => _install(release),
                child: Text(context.strings.install),
              )
            else if (!_busy)
              OutlinedButton(
                onPressed: _refresh,
                child: Text(context.strings.checkAgain),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.strings.cancel),
            ),
          ],
        ),
      ),
    );
  }
}
