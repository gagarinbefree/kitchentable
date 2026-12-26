import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_android/shared_preferences_android.dart';

import 'chat.dart';
import 'client_platform.dart';

SharedPreferencesAsync openProfilePreferences() => !isAndroidDevice
    ? SharedPreferencesAsync()
    : SharedPreferencesAsync(
        options: const SharedPreferencesAsyncAndroidOptions(
          backend: SharedPreferencesAndroidBackendLibrary.SharedPreferences,
          originalSharedPreferencesOptions:
              AndroidSharedPreferencesStoreOptions(
                fileName: 'local_profile_names',
              ),
        ),
      );

final profilePreferencesProvider = Provider((ref) => openProfilePreferences());
final initialProfileNamesProvider = Provider((ref) => const <int?, String>{});
final profileNamesProvider = NotifierProvider<ProfileNames, Map<int?, String>>(
  ProfileNames.new,
);

final displayNamesProvider = Provider<Map<int?, String>>(
  (ref) => {
    ...ref.watch(qrNamesProvider),
    ...ref.watch(directChatProvider.select((s) => s.groupNames)),
    ...ref.watch(profileNamesProvider),
  },
);

// QR names are hints from another device, not manually edited labels.
final initialQrNamesProvider = Provider((ref) => const <int, String>{});
final qrNamesProvider = NotifierProvider<QrNames, Map<int, String>>(
  QrNames.new,
);

class QrNames extends Notifier<Map<int, String>> {
  @override
  Map<int, String> build() => ref.watch(initialQrNamesProvider);

  Future<void> remember(int peer, String name) async {
    await ref.read(profilePreferencesProvider).setString('qrName.$peer', name);
    if (ref.mounted) state = {...state, peer: name};
  }
}

// The Android notification may be posted before Flutter starts.
final androidContactNamesProvider = FutureProvider<void>((ref) async {
  final names = ref.watch(
    directChatProvider.select(
      (s) => s.connection == Connection.online ? s.groupNames : null,
    ),
  );
  if (names == null) return;
  final prefs = ref.watch(profilePreferencesProvider);
  final encoded = jsonEncode({
    for (final e in names.entries) e.key.toString(): e.value,
  });
  if (await prefs.getString('contactNames') != encoded && ref.mounted) {
    await prefs.setString('contactNames', encoded);
  }
});

// Serialize profile edits so that a slow initial upload cannot undo a later edit.
final _profileUploads = Provider((ref) => _ProfileUploads());

class _ProfileUploads {
  Future<void> _tail = Future.value();
  Future<void> enqueue(Future<void> Function() job) {
    final request = _tail.then((_) => job());
    _tail = request.catchError((Object _) {});
    return request;
  }
}

// Keep device-specific contact labels private. A linked device without a name
// must not clear a name already supplied by another device.
final contactProfileSyncProvider = FutureProvider<void>((ref) async {
  final owner = ref.watch(
    directChatProvider.select(
      (s) => s.connection == Connection.online ? s.number : null,
    ),
  );
  final name =
      ref.watch(profileNamesProvider.select((names) => names[null])) ?? '';
  if (owner == null) return;
  final prefs = ref.watch(profilePreferencesProvider);
  final transport = ref.watch(directTransportProvider);
  final key = 'sharedName.$owner';
  await ref.watch(_profileUploads).enqueue(() async {
    final previous = await prefs.getString(key);
    if (!ref.mounted || (previous ?? '') == name) return;
    await transport.shareContactProfile(name);
    await prefs.setString(key, name);
  });
});

// A null key identifies the device owner's profile, even before connecting.
Future<Map<int?, String>> readProfileNames(
  SharedPreferencesAsync prefs, {
  Map<int, String>? qrNames,
}) async {
  final names = <int?, String>{};
  for (final entry in (await prefs.getAll()).entries) {
    if (entry.key.startsWith('qrName.') && entry.value is String) {
      final peer = int.tryParse(entry.key.substring(7));
      if (peer != null) qrNames?[peer] = entry.value as String;
      continue;
    }
    final id = int.tryParse(entry.key);
    if (entry.key != 'self' && id == null) continue;
    if (entry.value case final String name) names[id] = name;
  }
  return names;
}

class ProfileNames extends Notifier<Map<int?, String>> {
  @override
  Map<int?, String> build() => ref.watch(initialProfileNamesProvider);

  Future<void> save(int? peer, String input) async {
    final name = input.trim();
    final prefs = ref.read(profilePreferencesProvider);
    final key = peer?.toString() ?? 'self';
    if (name.isEmpty) {
      await prefs.remove(key);
      if (ref.mounted) state = {...state}..remove(peer);
    } else {
      await prefs.setString(key, name);
      if (ref.mounted) state = {...state, peer: name};
    }
  }
}

class ProfileEditor extends ConsumerStatefulWidget {
  const ProfileEditor({required this.number, this.isMine = false, super.key});
  final int? number;
  final bool isMine;

  @override
  ConsumerState<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends ConsumerState<ProfileEditor> {
  int? get _key => widget.isMine ? null : widget.number;
  late final _name = TextEditingController(
    text: ref.read(displayNamesProvider)[_key],
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    if (widget.isMine && _name.text.trim().length > 256) {
      setState(() => _error = 'Сократите имя до 256 символов.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(profileNamesProvider.notifier).save(_key, _name.text);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Не удалось сохранить имя. Попробуйте ещё раз.';
        });
      }
    }
  }

  Future<void> _hideContact() async {
    final peer = widget.number;
    if (widget.isMine || peer == null || _saving) return;
    final label = ref.read(displayNamesProvider)[peer] ?? 'Абонент $peer';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Скрыть абонента?'),
        content: Text(
          '«$label» исчезнет только из вашего списка. Переписка сохранится. Следующее входящее сообщение вернёт абонента в список.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Скрыть'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(directChatProvider.notifier).hideContact(peer);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } on Exception {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось скрыть абонента. Проверьте соединение и повторите попытку.',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.isMine ? 'Мой профиль' : 'Профиль абонента'),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.number != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: SelectableText('Номер абонента: ${widget.number}'),
            ),
          TextField(
            controller: _name,
            enabled: !_saving,
            textCapitalization: TextCapitalization.words,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: 'Имя',
              helperText: widget.isMine
                  ? 'Имя видно вашим контактам и при сканировании QR-кода.'
                  : 'Имя видно только на этом устройстве.',
              helperMaxLines: 4,
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: const Text('Отмена'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: const Text('Сохранить'),
              ),
            ],
          ),
          if (!widget.isMine && widget.number != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: _saving ? null : _hideContact,
                icon: const Icon(Icons.person_remove_outlined),
                label: const Text('Скрыть из списка'),
              ),
            ),
        ],
      ),
    ),
  );
}
