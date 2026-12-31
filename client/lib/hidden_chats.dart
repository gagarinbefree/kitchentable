import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'avatars.dart';
import 'chat.dart';
import 'groups.dart';
import 'inbox_list.dart';
import 'offline.dart';
import 'profiles.dart';
import 'room_transport.dart';
import 'saved_notes.dart';

// Server timestamps keep linked devices independent of local clock settings.
final _markers = StreamProvider.autoDispose.family<Map<String, int>, int>((
  ref,
  owner,
) {
  final online = ref.watch(
    directChatProvider.select((s) => s.connection == Connection.online),
  );
  if (!online) return const Stream.empty();
  final cache = ref.watch(offlineProvider);
  return ref.watch(directTransportProvider).hiddenChats(owner).map((markers) {
    cache?.remember(owner, 'hiddenChats', markers);
    return markers;
  });
});

typedef _Marker = ({int owner, String key, int at});

// Delete the marker permanently, even if the new message is later removed.
final _restore = FutureProvider.autoDispose.family<void, _Marker>((ref, m) {
  return ref.watch(directTransportProvider).restoreChat(m.key, m.at);
});

final hiddenChatsProvider = Provider.autoDispose<Map<String, int>>((ref) {
  final chat = ref.watch(directChatProvider);
  final owner = chat.number;
  if (owner == null) return const {};
  final cached = ref.watch(offlineProvider)?.extra['hiddenChats'] as Map?;
  final markers =
      ref.watch(_markers(owner)).value ??
      cached?.cast<String, int>() ??
      const <String, int>{};
  if (markers.isEmpty) return const {};
  final hidden = <String, int>{};
  void reveal(String key, int at) {
    if (chat.connection == Connection.online) {
      ref.watch(_restore((owner: owner, key: key, at: at)));
    }
  }

  if (markers['saved'] case final at?) {
    final last = ref.watch(savedNotesProvider(recentNotes(owner))).firstOrNull;
    if (last != null && last['time'] > at) {
      reveal('saved', at);
    } else {
      hidden['saved'] = at;
    }
  }
  for (final peer in chat.contacts) {
    final key = 'chat:$peer';
    final at = markers[key];
    if (at != null && peer != administratorNumber) hidden[key] = at;
  }
  for (final message in chat.messages.reversed) {
    if (hidden.isEmpty) break;
    final key = 'chat:${message.sender}';
    final at = hidden[key];
    if (at != null &&
        message.recipient == owner &&
        message.time.microsecondsSinceEpoch > at) {
      hidden.remove(key);
      reveal(key, at);
    }
  }
  for (final entry
      in ref.watch(groupEntriesProvider).value ?? const <GroupEntry>[]) {
    final session = entry.session;
    final key = 'group:${entry.id}';
    final at = markers[key];
    if (at == null || session == null) continue;
    final posts = ref
        .watch(groupHistoryProvider((session: session, limit: historyPageSize)))
        .value;
    if (session.joinedAt.microsecondsSinceEpoch > at ||
        (posts?.any(
              (p) =>
                  !p.joined &&
                  p.incomingFor(session.id, owner) &&
                  (p.sentAt?.microsecondsSinceEpoch ?? 0) > at,
            ) ??
            false)) {
      reveal(key, at);
    } else {
      hidden[key] = at;
    }
  }
  return hidden;
});

// Older clients used a flag on the contact itself. Only query it on this page.
final _legacyContacts = StreamProvider.autoDispose<List<int>>((ref) {
  final (owner, online) = ref.watch(
    directChatProvider.select(
      (s) => (s.number, s.connection == Connection.online),
    ),
  );
  if (!online || owner == null) return Stream.value(const []);
  return ref.watch(directTransportProvider).legacyHiddenContacts(owner);
});

class HiddenChatsPage extends ConsumerStatefulWidget {
  const HiddenChatsPage({super.key});
  @override
  ConsumerState<HiddenChatsPage> createState() => _HiddenChatsPageState();
}

class _HiddenChatsPageState extends ConsumerState<HiddenChatsPage> {
  final _busy = <String>{};

  Future<void> _show(String key, int? at) async {
    if (_busy.contains(key)) return;
    setState(() => _busy.add(key));
    try {
      final transport = ref.read(directTransportProvider);
      final restore = at == null
          ? transport.restoreLegacyContact(int.parse(key.split(':').last))
          : transport.restoreChat(key, at);
      await restore.timeout(const Duration(seconds: 15));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(strings.couldNotRestoreTheChatCheckYourConnection),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(key));
    }
  }

  @override
  Widget build(BuildContext context) {
    final hidden = <String, int?>{
      for (final peer in ref.watch(_legacyContacts).value ?? const <int>[])
        if (peer != administratorNumber) 'chat:$peer': null,
      ...ref.watch(hiddenChatsProvider),
    };
    final names = ref.watch(displayNamesProvider);
    final online =
        ref.watch(directChatProvider).connection == Connection.online;
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.hiddenChats)),
      body: SafeArea(
        child: hidden.isEmpty
            ? Center(child: Text(context.strings.noHiddenChats))
            : ListView(
                children: [
                  if (!online)
                    ListTile(
                      title: Text(
                        context.strings.connectToTheInternetToRestoreThisChat,
                      ),
                    ),
                  for (final item in hidden.entries)
                    Consumer(
                      builder: (context, ref, _) {
                        final key = item.key;
                        final group = key.startsWith('group:');
                        final id = key.split(':').last;
                        final saved = key == 'saved';
                        final owner = ref.watch(
                          directChatProvider.select((s) => s.number),
                        );
                        if (saved && owner == null) {
                          return const SizedBox.shrink();
                        }
                        final peer = group || saved ? null : int.parse(id);
                        return ListTile(
                          leading: InboxAvatar(
                            saved
                                ? AvatarId.saved(owner!)
                                : peer == null
                                ? AvatarId.group(id)
                                : AvatarId.user(peer),
                            fallback: Icon(
                              saved
                                  ? Icons.bookmark_outline
                                  : group
                                  ? Icons.groups_outlined
                                  : Icons.person_outline,
                            ),
                          ),
                          title: Text(
                            saved
                                ? ref.watch(
                                    savedProfileProvider(owner!),
                                  )['name']
                                : peer == null
                                ? groupLabel(
                                    id,
                                    ref
                                            .watch(groupDetailsProvider(id))
                                            .value
                                            ?.title ??
                                        context.strings.group,
                                  )
                                : names[peer] ??
                                      context.strings.contactNumberLabel(peer),
                          ),
                          trailing: IconButton(
                            tooltip: context.strings.restoreToList,
                            icon: const Icon(Icons.visibility_outlined),
                            onPressed: !online || _busy.contains(key)
                                ? null
                                : () => _show(key, item.value),
                          ),
                        );
                      },
                    ),
                ],
              ),
      ),
    );
  }
}
