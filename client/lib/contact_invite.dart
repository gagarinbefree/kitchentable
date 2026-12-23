import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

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
          () =>
              _error = 'Не удалось получить приглашение. Проверьте соединение.',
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
      _error = invite == null ? 'Это не приглашение KitchenTable.' : null;
    });
    if (invite == null) return;
    final token = invite.token;
    try {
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
      if (!mounted) return;
      final a = await ref
          .read(directChatProvider.notifier)
          .requestApproval(token);
      if (!mounted) return;
      setState(() {
        _submitted = a;
        _scannedName = name;
      });
      if (a.status == 'approved') Navigator.of(context).pop();
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Exception {
      if (mounted) {
        setState(
          () => _error = 'Не удалось отправить заявку. Проверьте соединение.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(directChatProvider.select((state) => state.contacts), (
      previous,
      next,
    ) {
      if (!_busy &&
          !_scanning &&
          _submitted == null &&
          _ownToken != null &&
          previous != null &&
          next.any((peer) => !previous.contains(peer)) &&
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
        appBar: AppBar(title: const Text('Добавить абонента')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(_scannedName ?? 'Абонент ${approval.peer}'),
              ApprovalNotice(approval),
              if (approval.status != 'pending')
                OutlinedButton(
                  onPressed: _generate,
                  child: const Text('Показать мой QR'),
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
      appBar: AppBar(title: const Text('Добавить абонента')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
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
                  errorBuilder: (_, _) => const Center(
                    child: Text(
                      'Для сканирования разрешите доступ к камере в настройках приложения.',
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
                  semanticsLabel: 'Мой QR-код',
                ),
              )
            else if (ownCode != null)
              const Text(
                'Имя слишком длинное для QR-кода. Сократите его в профиле.',
              ),
            if (ownCode == null && _error == null && !_scanning && !_busy)
              const Text('Срок действия QR-кода истёк.'),
            if (!_scanning && ownCode != null && ownCode.length <= 2800)
              const Center(
                child: Text('Покажите код собеседнику. Он действует 5 минут.'),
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
                child: const Text('Сканировать QR'),
              ),
            if (!_scanning &&
                _ownToken != null &&
                ownName != null &&
                ownName.isNotEmpty)
              OutlinedButton(
                onPressed: () => setState(() => _includeName = !_includeName),
                child: Text(
                  _includeName ? 'QR для старой версии' : 'QR с именем',
                ),
              ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _busy ? null : _generate,
              child: Text(_scanning ? 'Показать мой QR' : 'Обновить мой QR'),
            ),
          ],
        ),
      ),
    );
  }
}
