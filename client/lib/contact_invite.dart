import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'localization.dart';
import 'chat.dart';
import 'client_platform.dart';
import 'desktop_qr.dart';
import 'approval_status.dart';
import 'room_transport.dart';

import 'package:crypto/crypto.dart';

import 'profiles.dart';

final _contactToken = RegExp(r'^[0-9a-f]{64}$');

class ContactInvite {
  const ContactInvite(this.token, this.name);
  final String token;
  final String? name;
}

String contactInviteCode(String token, String? name) {
  final value = name?.trim();
  return Uri(
    scheme: 'kitchentable',
    host: 'contact',
    path: '/$token',
    queryParameters: value == null || value.isEmpty ? null : {'name': value},
  ).toString();
}

ContactInvite? parseContactInvite(String? value) {
  if (value == null || value.length > 2800) return null;
  try {
    final uri = Uri.parse(value);
    if (uri.scheme != 'kitchentable' ||
        uri.host != 'contact' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasFragment ||
        uri.pathSegments.length != 1 ||
        !_contactToken.hasMatch(uri.pathSegments.single)) {
      return null;
    }
    final parameters = uri.queryParametersAll;
    if (parameters.keys.any((key) => key != 'name') ||
        (parameters['name']?.length ?? 0) > 1) {
      return null;
    }
    final name = parameters['name']?.single.trim();
    return ContactInvite(
      uri.pathSegments.single,
      name == null || name.isEmpty ? null : name,
    );
  } on FormatException {
    return null;
  }
}

String? contactToken(String? value) => parseContactInvite(value)?.token;

class ContactInvitePage extends ConsumerStatefulWidget {
  const ContactInvitePage({super.key});
  @override
  ConsumerState<ContactInvitePage> createState() => _ContactInvitePageState();
}

class _ContactInvitePageState extends ConsumerState<ContactInvitePage> {
  String? _ownToken;
  ContactApproval? _submitted;
  String? _scannedName;
  String? _error;
  bool _scanning = false;
  bool _busy = true;
  bool _includeName = true;
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  Future<void> _generate() async {
    _expiry?.cancel();
    setState(() {
      _busy = true;
      _error = null;
      _ownToken = null;
      _submitted = null;
      _scannedName = null;
      _scanning = false;
    });
    try {
      final token = await ref.read(directChatProvider.notifier).createInvite();
      if (!mounted) return;
      setState(() => _ownToken = token);
      _expiry = Timer(const Duration(minutes: 5), () {
        if (mounted) setState(() => _ownToken = null);
      });
    } on Exception {
      if (mounted) {
        setState(
          () => _error = strings.couldNotGetAnInvitationCheckYourConnection,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _scan() {
    setState(() {
      _error = null;
      _submitted = null;
      _scannedName = null;
      _scanning = true;
    });
  }

  Future<void> _detected(String? value) async {
    if (!_scanning || _busy) return;
    final invite = parseContactInvite(value);
    setState(() {
      _scanning = false;
      _busy = invite != null;
      _error = invite == null ? strings.thisIsNotAKitchentableInvitation : null;
    });
    if (invite == null) return;
    await _submit(() async {
      final token = invite.token;
      final name = invite.name;
      if (name != null) {
        final bytes = [
          for (var i = 0; i < token.length; i += 2)
            int.parse(token.substring(i, i + 2), radix: 16),
        ];
        await ref
            .read(profilePreferencesProvider)
            .setString('approvalName.${sha256.convert(bytes)}', name);
      }
      if (!mounted) throw FormatException(strings.screenClosed);
      return ref.read(directChatProvider.notifier).requestApproval(token);
    }, name: invite.name);
  }

  Future<void> _byNumber() async {
    if (_busy) return;
    final peer = await showDialog<int>(
      context: context,
      builder: (_) => const _NumberDialog(),
    );
    if (!mounted || peer == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    await _submit(
      () => ref.read(directTransportProvider).requestNumberApproval(peer),
    );
  }

  Future<void> _submit(
    Future<ContactApproval> Function() send, {
    String? name,
  }) async {
    try {
      final a = await send();
      if (!mounted) return;
      setState(() {
        _submitted = a;
        _scannedName = name;
      });
      final latest = ref.read(currentApprovalProvider).value;
      if (a.status == 'approved' ||
          (latest?.id == a.id && latest?.status == 'approved')) {
        Navigator.of(context).pop();
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Exception {
      if (mounted) {
        setState(
          () => _error = strings.couldNotSendTheRequestCheckYourConnection,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(directChatProvider, (previous, next) {
      if (!_busy &&
          !_scanning &&
          _submitted == null &&
          _ownToken != null &&
          previous != null &&
          previous.connection == Connection.online &&
          next.contacts.any((peer) => !previous.contacts.contains(peer)) &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    });
    final latest = ref.watch(currentApprovalProvider).value;
    ref.listen(currentApprovalProvider, (_, next) {
      final a = next.value;
      if (a != null &&
          a.status == 'approved' &&
          a.id == _submitted?.id &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    });
    final approval = latest?.id == _submitted?.id
        ? latest ?? _submitted
        : _submitted;
    if (approval != null) {
      return Scaffold(
        appBar: AppBar(title: Text(context.strings.addContact)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                ref.watch(displayNamesProvider)[approval.peer] ??
                    _scannedName ??
                    context.strings.contactNumberLabel(approval.peer),
              ),
              ApprovalNotice(approval),
              if (approval.status != 'pending')
                OutlinedButton(
                  onPressed: _generate,
                  child: Text(context.strings.showMyQrCode),
                ),
            ],
          ),
        ),
      );
    }
    final ownName = ref.watch(profileNamesProvider)[null];
    final ownCode = _ownToken == null
        ? null
        : contactInviteCode(_ownToken!, _includeName ? ownName : null);
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.addContact)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (!_scanning) ...[
              OutlinedButton.icon(
                onPressed: _busy ? null : _byNumber,
                icon: const Icon(Icons.dialpad),
                label: Text(context.strings.addByNumber),
              ),
              const SizedBox(height: 12),
            ],
            if (_scanning && isWindowsDesktop)
              DesktopQr(onCode: _detected)
            else if (_scanning)
              AspectRatio(
                aspectRatio: 1,
                child: MobileScanner(
                  onDetect: (capture) {
                    if (capture.barcodes.isNotEmpty) {
                      _detected(capture.barcodes.first.rawValue);
                    }
                  },
                  errorBuilder: (_, _) => Center(
                    child: Text(
                      context.strings.allowCameraAccessInAppSettingsToScan,
                    ),
                  ),
                ),
              )
            else if (_busy)
              const Center(child: CircularProgressIndicator())
            else if (ownCode != null && ownCode.length <= 2800)
              Center(
                child: QrImageView(
                  data: ownCode,
                  size: 240,
                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.all(20),
                  semanticsLabel: context.strings.myQrCode,
                ),
              )
            else if (ownCode != null)
              Text(context.strings.yourNameIsTooLongForAQr),
            if (ownCode == null && _error == null && !_scanning && !_busy)
              Text(context.strings.thisQrCodeHasExpired),
            if (!_scanning && ownCode != null && ownCode.length <= 2800)
              Center(
                child: Text(context.strings.showThisCodeToYourContactItIs),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!),
              ),
            const SizedBox(height: 20),
            if (!_scanning)
              FilledButton(
                onPressed: _busy ? null : _scan,
                child: Text(context.strings.scanQrCode),
              ),
            if (!_scanning &&
                _ownToken != null &&
                ownName != null &&
                ownName.isNotEmpty)
              OutlinedButton(
                onPressed: () => setState(() => _includeName = !_includeName),
                child: Text(
                  _includeName
                      ? context.strings.qrForOlderVersions
                      : context.strings.qrWithName,
                ),
              ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _busy ? null : _generate,
              child: Text(
                _scanning
                    ? context.strings.showMyQrCode
                    : context.strings.refreshMyQrCode,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NumberDialog extends ConsumerStatefulWidget {
  const _NumberDialog();
  @override
  ConsumerState<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends ConsumerState<_NumberDialog> {
  final _form = GlobalKey<FormState>();
  int? _number;

  void _send() {
    if (!_form.currentState!.validate()) return;
    _form.currentState!.save();
    Navigator.pop(context, _number);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.strings.addByNumber),
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: context.strings.contactNumber,
              errorMaxLines: 3,
            ),
            validator: (input) {
              final text = input?.trim() ?? '';
              final n = int.tryParse(text);
              if (!RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(text) ||
                  n == null ||
                  n > 9007199254740991) {
                return context.strings.checkTheContactNumber;
              }
              final chat = ref.read(directChatProvider);
              if (n == chat.number) return context.strings.thisIsYourNumber;
              if (chat.contacts.contains(n)) {
                return context.strings.alreadyInYourContacts;
              }
              return null;
            },
            onSaved: (text) => _number = int.parse(text!.trim()),
            onFieldSubmitted: (_) => _send(),
          ),
          const SizedBox(height: 12),
          Text(context.strings.onceTheAdministratorApprovesEachOfYouWill),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.strings.cancel),
      ),
      FilledButton(onPressed: _send, child: Text(context.strings.sendRequest)),
    ],
  );
}
