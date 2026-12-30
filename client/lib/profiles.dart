import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_android/shared_preferences_android.dart';

import 'localization.dart';
import 'chat.dart';
import 'avatars.dart';
import 'avatar_editor.dart';
import 'client_platform.dart';
import 'room_transport.dart';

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

final displayNamesProvider = Provider<Map<int?, String>>((ref) {
  final shared = ref.watch(directChatProvider.select((s) => s.groupNames));
  final hasAdmin = ref.watch(
    directChatProvider.select((s) => s.contacts.contains(administratorNumber)),
  );
  return {
    ...ref.watch(qrNamesProvider),
    ...shared,
    ...ref.watch(profileNamesProvider),
    if (hasAdmin)
      administratorNumber:
          shared[administratorNumber] ?? initialAdministratorName,
  };
});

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
  final admin =
      owner == administratorNumber && transport is AdministratorAccess;
  final key = admin ? 'sharedName.$owner.admin.v1' : 'sharedName.$owner';
  await ref.watch(_profileUploads).enqueue(() async {
    final previous = await prefs.getString(key);
    // Never republish an old local name when opening a linked admin device.
    if (admin && ref.mounted && (previous == null || previous == name)) {
      final remote = await (transport as AdministratorAccess)
          .administratorName();
      if (!ref.mounted) return;
      final current = remote.isEmpty ? initialAdministratorName : remote;
      await prefs.setString(key, current);
      if (ref.mounted && name != current) {
        await ref.read(profileNamesProvider.notifier).save(null, current);
      }
      return;
    }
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
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _name.text = ref.read(displayNamesProvider)[_key] ?? '';
  }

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
      setState(() => _error = strings.shortenTheNameTo256Characters);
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
          _error = strings.couldNotSaveTheNameTryAgain;
        });
      }
    }
  }

  Future<void> _hideContact() async {
    final peer = widget.number;
    if (widget.isMine ||
        peer == null ||
        peer == administratorNumber ||
        _saving) {
      return;
    }
    final label =
        ref.read(displayNamesProvider)[peer] ??
        strings.contactNumberLabel(peer);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(strings.hideContact),
        content: Text(strings.confirmHideContact(label)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(strings.labelHide),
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
      await ref.read(directChatProvider.notifier).hideChat('chat:$peer');
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } on Exception {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(strings.couldNotHideTheContactCheckYourConnection),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.number;
    if (!widget.isMine && peer == administratorNumber) {
      return Scaffold(
        appBar: AppBar(title: Text(context.strings.administratorProfile)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: Avatar(
                  AvatarId.user(administratorNumber),
                  size: 88,
                  fallback: const Icon(
                    Icons.admin_panel_settings_outlined,
                    size: 48,
                  ),
                ),
              ),
              Text(
                ref.watch(displayNamesProvider)[peer] ??
                    initialAdministratorName,
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              SelectableText(context.strings.profileNumber(peer!)),
            ],
          ),
        ),
      );
    }
    final owner = ref.watch(directChatProvider.select((s) => s.number));
    final transport = ref.watch(directTransportProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isMine
              ? context.strings.myProfile
              : context.strings.contactProfile,
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (peer != null)
              Center(
                child: Avatar(
                  AvatarId.user(peer),
                  size: 88,
                  fallback: CircleAvatar(
                    radius: 44,
                    child: Icon(
                      peer == administratorNumber
                          ? Icons.admin_panel_settings_outlined
                          : Icons.person_outline,
                      size: 44,
                    ),
                  ),
                ),
              ),
            if (widget.isMine && peer != null && peer == owner)
              Center(
                child: TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => AvatarEditor(id: AvatarId.user(peer)),
                    ),
                  ),
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: Text(context.strings.changePhoto),
                ),
              ),
            const SizedBox(height: 12),
            if (widget.number != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: SelectableText(
                  context.strings.profileNumber(widget.number!),
                ),
              ),
            TextField(
              controller: _name,
              enabled: !_saving,
              textCapitalization: TextCapitalization.words,
              onSubmitted: (_) => _save(),
              decoration: InputDecoration(
                labelText: context.strings.name,
                helperText: widget.isMine
                    ? context.strings.yourContactsAndPeopleScanningYourQrCode
                    : context.strings.onlyVisibleOnThisDevice,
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
                  child: Text(context.strings.cancel),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(context.strings.save),
                ),
              ],
            ),
            if (!widget.isMine && peer != null && peer != administratorNumber)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _saving ? null : _hideContact,
                  icon: const Icon(Icons.visibility_off_outlined),
                  label: Text(context.strings.hideFromList),
                ),
              ),
            if (!widget.isMine &&
                peer != null &&
                peer != administratorNumber &&
                owner == administratorNumber &&
                transport is AdministratorAccess)
              _Moderation(peer: peer, access: transport as AdministratorAccess),
          ],
        ),
      ),
    );
  }
}

class _Moderation extends StatefulWidget {
  const _Moderation({required this.peer, required this.access});
  final int peer;
  final AdministratorAccess access;

  @override
  State<_Moderation> createState() => _ModerationState();
}

class _ModerationState extends State<_Moderation> {
  late Future<bool> _status = widget.access.moderation(widget.peer);

  void _update({bool? banned}) {
    final request = widget.access.moderation(widget.peer, banned: banned);
    setState(() {
      _status = request;
    });
  }

  Future<void> _confirm(bool block, String action) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          strings.blockPrompt((action).toString(), (widget.peer).toString()),
        ),
        content: Text(
          block
              ? strings.thisNumberWillLoseAccessToTheApp
              : strings.chatsAndCallsWillBeAvailableOnAll,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      _update(banned: block);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _status,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError) {
        return TextButton.icon(
          onPressed: () => _update(),
          icon: const Icon(Icons.refresh),
          label: Text(context.strings.couldNotCheckBlockStatusRetry),
        );
      }
      final blocked = snapshot.requireData;
      final action = blocked ? context.strings.unblock : context.strings.block;
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          style: blocked
              ? null
              : TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
          onPressed: () => _confirm(!blocked, action),
          icon: Icon(blocked ? Icons.lock_open : Icons.block),
          label: Text(action),
        ),
      );
    },
  );
}
