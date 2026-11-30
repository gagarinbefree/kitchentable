import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'chat.dart';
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
  String? _scannedToken;
  String? _scannedName;
  int? _peer;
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
      _scannedToken = null;
      _scannedName = null;
      _peer = null;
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
      _scannedToken = null;
      _scannedName = null;
      _peer = null;
      _scanning = true;
    });
  }

  Future<void> _detected(BarcodeCapture capture) async {
    if (!_scanning || _busy || capture.barcodes.isEmpty) return;
    final invite = parseContactInvite(capture.barcodes.first.rawValue);
    setState(() {
      _scanning = false;
      _busy = invite != null;
      _error = invite == null ? 'Это не приглашение KitchenTable.' : null;
    });
    if (invite == null) return;
    final token = invite.token;
    try {
      final peer = await ref
          .read(directChatProvider.notifier)
          .previewInvite(token);
      if (mounted) {
        setState(() {
          _scannedToken = token;
          _scannedName = invite.name;
          _peer = peer;
        });
      }
    } on Exception {
      if (mounted) {
        setState(
          () => _error =
              'Приглашение недоступно. Попросите собеседника обновить QR-код.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _accept() async {
    if (_busy || _scannedToken == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final peer = await ref
          .read(directChatProvider.notifier)
          .acceptInvite(_scannedToken!);
      final name = _scannedName;
      if (name != null && ref.read(profileNamesProvider)[peer] == null) {
        await ref.read(profileNamesProvider.notifier).save(peer, name);
      }
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(
          () => _error = 'Не удалось добавить абонента. Проверьте соединение или отсканируйте новый QR-код.',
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
          _scannedToken == null &&
          _ownToken != null &&
          previous != null &&
          next.any((peer) => !previous.contains(peer)) &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    });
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
            if (_scanning)
              AspectRatio(
                aspectRatio: 1,
                child: MobileScanner(
                  onDetect: _detected,
                  errorBuilder: (_, _) => const Center(
                    child: Text(
                      'Для сканирования разрешите доступ к камере в настройках приложения.',
                    ),
                  ),
                ),
              )
            else if (_busy && _peer == null)
              const Center(child: CircularProgressIndicator())
            else if (_peer != null)
              Text(
                _scannedName == null
                    ? 'Добавить абонента $_peer?'
                    : 'Добавить абонента $_scannedName ($_peer)?',
                style: Theme.of(context).textTheme.titleLarge,
              )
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
            if (ownCode == null &&
                _error == null &&
                !_scanning &&
                !_busy &&
                _peer == null)
              const Text('Срок действия QR-кода истёк.'),
            if (!_scanning &&
                _peer == null &&
                ownCode != null &&
                ownCode.length <= 2800)
              const Center(
                child: Text('Покажите код собеседнику. Он действует 5 минут.'),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!),
              ),
            const SizedBox(height: 20),
            if (_peer != null)
              FilledButton(
                onPressed: _busy ? null : _accept,
                child: const Text('Добавить в контакты'),
              ),
            if (!_scanning && _peer == null)
              FilledButton(
                onPressed: _busy ? null : _scan,
                child: const Text('Сканировать QR'),
              )
            else if (!_scanning)
              OutlinedButton(
                onPressed: _busy ? null : _scan,
                child: const Text('Сканировать QR'),
              ),
            if (!_scanning &&
                _peer == null &&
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
              child: Text(
                _scanning || _peer != null
                    ? 'Показать мой QR'
                    : 'Обновить мой QR',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
