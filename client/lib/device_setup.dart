import 'localization.dart';
import 'language_picker.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'activity_bar.dart';
import 'appearance.dart';
import 'chat.dart';
import 'client_platform.dart';
import 'desktop_qr.dart';
import 'device_access.dart';
import 'device_link.dart';
import 'device_services.dart';
import 'firebase_transport.dart';
import 'messaging_keys.dart';
import 'profiles.dart';
import 'update_page.dart' if (dart.library.js_interop) 'web_update_page.dart';

DeviceAccess _access(WidgetRef ref) => DeviceAccess(
  ref.read(directTransportProvider) as FirebaseDirect,
  ref.read(themePreferencesProvider),
);

class DeviceSetup extends ConsumerStatefulWidget {
  const DeviceSetup({required this.initial, required this.home, super.key});
  final String initial;
  final Widget Function() home;
  @override
  ConsumerState<DeviceSetup> createState() => _DeviceSetupState();
}

class _DeviceSetupState extends ConsumerState<DeviceSetup> {
  late final api = _access(ref);
  late String state = widget.initial;
  final input = TextEditingController();
  Timer? timer;
  bool recovery = false, busy = false, ready = false;
  String? error, qr;
  Map<String, dynamic>? approved;
  Map<String, dynamic> get request => jsonDecode(state) as Map<String, dynamic>;

  @override
  void initState() {
    super.initState();
    if (widget.initial.isNotEmpty) scheduleMicrotask(() => run(check));
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (!mounted || busy) return;
    timer?.cancel();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      state =
          await ref.read(themePreferencesProvider).getString(setupKey) ?? '';
      error = e is DeviceError
          ? e.message
          : strings.couldNotCompleteTheActionCheckYourConnection;
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> start() async {
    final number = int.tryParse(input.text.trim());
    if (recovery &&
        (number == null || number <= 0 || number > 9007199254740991)) {
      error = strings.enterAContactNumber;
      return;
    }
    state = await api.start(recovery ? number : null);
    await prepare();
  }

  Future<void> prepare() async {
    await api.post('start', request['id'], {
      'number': request['number'],
      'nonce': request['nonce'],
    });
    await check();
  }

  Future<void> enter(Map<int?, String> names) async {
    if (!mounted) return;
    final profiles = ref.read(profileNamesProvider.notifier);
    for (final e in names.entries) {
      await profiles.save(e.key, e.value);
    }
    final staged = await ref.read(themePreferencesProvider).getString(setupKey);
    if (staged == null ||
        staged.isEmpty ||
        jsonDecode(staged)['id'] != request['id']) {
      throw DeviceError(strings.reopenTheApp);
    }
    await api.update(staged, null);
    ready = true;
  }

  Future<void> check() async {
    if (request['finishing'] == true) {
      await enter(await api.resume(state));
      return;
    }
    final id = request['id'] as String;
    final result = await api.post('status', id);
    if (!mounted) return;
    switch (result['state']) {
      case 'pending':
        if (request['number'] == null) {
          qr ??= (await deviceTicket(api.credential, id)).code;
        }
        if (mounted) {
          timer = Timer(const Duration(seconds: 8), () => run(check));
        }
      case 'approved':
        if (request['number'] != null) {
          await enter(await api.finish(state, result));
        } else {
          approved = result;
        }
      case 'expired':
      case 'cancelled':
      case 'rejected':
        await api.update(state, '');
        state = '';
        qr = null;
        approved = null;
        error = result['state'] == 'rejected'
            ? strings.theAdministratorDeclinedTheRecoveryRequest
            : strings.theRequestExpiredTryAgain;
      default:
        throw DeviceError(strings.reopenTheApp);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ready) return widget.home();
    final pending = state.isNotEmpty;
    final id = pending ? request['id'] as String : null;
    final number = pending ? request['number'] : null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('KitchenTable'),
        actions: [
          IconButton(
            tooltip: context.strings.appLanguage,
            icon: const Icon(Icons.language),
            onPressed: () => chooseLanguage(context, ref),
          ),
          if (isWindowsDesktop && !pending)
            IconButton(
              tooltip: context.strings.updates,
              icon: const Icon(Icons.system_update),
              onPressed: busy
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const UpdatePage(),
                      ),
                    ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  if (!pending && !recovery) ...[
                    Text(
                      context.strings.signIn,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    FilledButton.icon(
                      onPressed: busy ? null : () => run(start),
                      icon: const Icon(Icons.qr_code),
                      label: Text(context.strings.signInWithQrCode),
                    ),
                    if (isWindowsDesktop)
                      Padding(
                        padding: EdgeInsets.only(top: 16),
                        child: Text(
                          context
                              .strings
                              .openKitchentableOnYourPhoneInSettingsChoose,
                        ),
                      ),
                    if (!isWindowsDesktop)
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                recovery = true;
                                error = null;
                              }),
                        child: Text(context.strings.recoverNumber),
                      ),
                    if (!isWindowsDesktop)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => run(() async {
                                await api.create();
                                ready = true;
                              }),
                        child: Text(context.strings.getANewNumber),
                      ),
                  ] else if (!pending) ...[
                    Text(context.strings.numberRecovery),
                    TextField(
                      controller: input,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: context.strings.contactNumber,
                      ),
                    ),
                    Text(context.strings.recoverWarning),
                    FilledButton(
                      onPressed: busy ? null : () => run(start),
                      child: Text(context.strings.requestRecovery),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              recovery = false;
                              error = null;
                            }),
                      child: Text(context.strings.labelBack),
                    ),
                  ] else ...[
                    if (approved != null) ...[
                      Text(
                        context.strings.signInAs(
                          (approved!["number"]).toString(),
                        ),
                      ),
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () => run(
                                () async =>
                                    enter(await api.finish(state, approved!)),
                              ),
                        child: Text(context.strings.signInDetail),
                      ),
                    ] else if (number != null) ...[
                      Text(context.strings.recoverNumberTitle(number)),
                      Text(
                        context
                            .strings
                            .waitingForAdministratorApprovalTheRequestIsValid,
                      ),
                    ] else if (qr != null) ...[
                      Text(
                        context
                            .strings
                            .onYourCurrentDeviceOpenSettingsChooseLink,
                      ),
                      Center(
                        child: QrImageView(
                          data: qr!,
                          size: 240,
                          backgroundColor: Colors.white,
                          semanticsLabel: context.strings.signInQrCode,
                        ),
                      ),
                    ],
                    Text(
                      context.strings.requestLabel(id!.substring(0, 8)),
                      textAlign: TextAlign.center,
                    ),
                    if (error == null && approved == null) const ActivityBar(),
                    if (error != null)
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => run(
                                request['finishing'] == true || qr != null
                                    ? check
                                    : prepare,
                              ),
                        child: Text(context.strings.labelRetry),
                      ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              await api.cancel(state);
                              state = '';
                              approved = null;
                              qr = null;
                              recovery = false;
                            }),
                      child: Text(context.strings.cancel),
                    ),
                  ],
                  if (isWindowsDesktop &&
                      busy &&
                      qr == null &&
                      approved == null)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        context.strings.preparingYourQrCodeTheFirstCheckMay,
                      ),
                    ),
                  if (busy && !pending) const ActivityBar(),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DeviceScanner extends ConsumerStatefulWidget {
  const DeviceScanner({super.key});
  @override
  ConsumerState<DeviceScanner> createState() => _DeviceScannerState();
}

class _DeviceScannerState extends ConsumerState<DeviceScanner> {
  bool busy = false;
  String? error;
  Future<void> scan(String? value) async {
    if (busy) return;
    final ticket = DeviceTicket.parse(value);
    if (ticket == null) {
      setState(() => error = strings.useTheSignInQrCodeFromYour);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.linkDevice),
        content: Text(strings.checkLinkRequest(ticket.id.substring(0, 8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(strings.labelLink),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (accepted != true) {
      Navigator.pop(context);
      return;
    }
    try {
      await _access(ref).link(ticket, ref.read(profileNamesProvider));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.finishSigningInOnTheNewDevice)),
      );
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is DeviceError
              ? e.message
              : strings.couldNotTransferTheKeyCheckYourConnection;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.strings.linkDeviceDetail)),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(context.strings.chooseSignInWithQrCodeOnThe),
          const SizedBox(height: 16),
          if (busy)
            const ActivityBar()
          else if (isWindowsDesktop)
            DesktopQr(onCode: scan)
          else
            AspectRatio(
              aspectRatio: 1,
              child: MobileScanner(
                onDetect: (capture) {
                  if (capture.barcodes.isNotEmpty) {
                    scan(capture.barcodes.first.rawValue);
                  }
                },
                errorBuilder: (_, _) => Center(
                  child: Text(context.strings.allowCameraAccessInSettings),
                ),
              ),
            ),
          if (error != null) Text(error!),
        ],
      ),
    ),
  );
}
