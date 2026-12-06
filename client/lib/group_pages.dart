import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'groups.dart';
import 'group_conversation.dart';
import 'profiles.dart';

String _myGroupName(WidgetRef ref) {
  final name = ref.read(profileNamesProvider)[null]?.trim() ?? '';
  return validGroupName(name)
      ? name
      : 'Абонент ${ref.read(directChatProvider).number}';
}

class CreateGroupPage extends ConsumerStatefulWidget {
  const CreateGroupPage({super.key});
  @override
  ConsumerState<CreateGroupPage> createState() => _CreateGroupPageState();
}

class _CreateGroupPageState extends ConsumerState<CreateGroupPage> {
  final _title = TextEditingController();
  final _selected = <int>{};
  String? _id;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _create(GroupStore store, List<int> guests) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await store.create(
        _id ??= store.newId(),
        _title.text.trim(),
        guests,
        _myGroupName(ref),
      );
      if (mounted) {
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      }
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Не удалось создать группу. Проверьте связь и выбранные контакты.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final contacts = ref.watch(directChatProvider.select((s) => s.contacts));
    final names = ref.watch(profileNamesProvider);
    final store = ref.watch(groupStoreProvider);
    final guests = _selected.where(contacts.contains).toList();
    final validTitle = validGroupName(_title.text);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Новая группа'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed:
                  !_saving && validTitle && guests.isNotEmpty && store != null
                  ? () => _create(store, guests)
                  : null,
              child: Text(_saving ? 'Создание…' : 'Создать'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: CustomScrollView(
                slivers: [
                  SliverList.list(
                    children: [
                      TextField(
                        controller: _title,
                        enabled: !_saving,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: 'Название группы',
                          errorText:
                              _title.text.trim().isNotEmpty && !validTitle
                              ? 'Сократите название группы'
                              : null,
                        ),
                      ),
                      if (_error != null) Text(_error!),
                      if (contacts.isEmpty)
                        const ListTile(
                          title: Text('Сначала добавьте абонента по QR-коду'),
                        ),
                      if (guests.length == maxInitialGuests)
                        const Text(
                          'При создании можно пригласить до 8 абонентов',
                        ),
                    ],
                  ),
                  SliverList.builder(
                    itemCount: contacts.length,
                    itemBuilder: (_, index) {
                      final peer = contacts[index];
                      return CheckboxListTile(
                        title: Text(names[peer] ?? 'Абонент $peer'),
                        value: _selected.contains(peer),
                        onChanged:
                            _saving ||
                                (!_selected.contains(peer) &&
                                    guests.length >= maxInitialGuests)
                            ? null
                            : (value) => setState(() {
                                if (value == true) {
                                  _selected.add(peer);
                                } else {
                                  _selected.remove(peer);
                                }
                              }),
                      );
                    },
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

class GroupTile extends ConsumerStatefulWidget {
  const GroupTile(this.entry, {super.key});
  final GroupEntry entry;
  @override
  ConsumerState<GroupTile> createState() => _GroupTileState();
}

class _GroupTileState extends ConsumerState<GroupTile> {
  bool _saving = false;
  Future<void> _respond(bool accept) async {
    final store = ref.read(groupStoreProvider);
    if (_saving || store == null) return;
    setState(() => _saving = true);
    try {
      await store.respond(
        widget.entry,
        name: accept ? _myGroupName(ref) : null,
      );
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось ответить. Проверьте связь и актуальность приглашения.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final title = ref.watch(groupTitleProvider(entry.id));
    final inviter = entry.inviter;
    final names = ref.watch(profileNamesProvider);
    if (title.hasError) {
      return ListTile(
        title: const Text('Не удалось загрузить группу'),
        trailing: IconButton(
          tooltip: 'Повторить',
          icon: const Icon(Icons.refresh),
          onPressed: () => ref.invalidate(groupTitleProvider(entry.id)),
        ),
      );
    }
    final label = title.value;
    return ListTile(
      leading: const Icon(Icons.groups_outlined),
      title: Text(label ?? 'Загрузка группы…'),
      subtitle: inviter == null
          ? (entry.session == null ? null : _GroupPreview(entry))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Приглашает ${names[inviter] ?? 'абонент $inviter'}'),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _saving || label == null
                          ? null
                          : () => _respond(true),
                      child: const Text('Принять'),
                    ),
                    TextButton(
                      onPressed: _saving || label == null
                          ? null
                          : () => _respond(false),
                      child: const Text('Отклонить'),
                    ),
                  ],
                ),
              ],
            ),
      onTap: entry.session == null || label == null
          ? null
          : () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => GroupConversation(
                  entry.session!,
                  label,
                  (_) => _GroupMembersPage(entry.id, label),
                ),
              ),
            ),
    );
  }
}

class _GroupPreview extends ConsumerWidget {
  const _GroupPreview(this.entry);
  final GroupEntry entry;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = entry.session!;
    final post = ref
        .watch(groupHistoryProvider((session: session, limit: 1)))
        .value
        ?.firstOrNull;
    if (post == null) return const SizedBox.shrink();
    final at = post.sentAt;
    final unread = at != null && post.id != entry.readId
        ? ref
                  .watch(
                    groupUnreadProvider((
                      session: session,
                      since: entry.readAt,
                      sinceId: entry.readId,
                      end: at,
                      endId: post.id,
                    )),
                  )
                  .value ??
              0
        : 0;
    return Row(
      children: [
        Expanded(
          child: Text(
            '${post.author}: ${post.body}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (unread > 0) Badge.count(count: unread),
      ],
    );
  }
}

class _GroupMembersPage extends ConsumerWidget {
  const _GroupMembersPage(this.id, this.title);
  final String id;
  final String title;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memberships = ref.watch(groupEntriesProvider);
    final active =
        memberships.value?.any((e) => e.id == id && e.inviter == null) ?? false;
    final names = ref.watch(profileNamesProvider);
    final myNumber = ref.watch(directChatProvider.select((s) => s.number));
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: !active
            ? const Center(child: Text('Группа недоступна'))
            : ref
                  .watch(groupRosterProvider(id))
                  .when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (_, _) => Center(
                      child: TextButton(
                        onPressed: () =>
                            ref.invalidate(groupRosterProvider(id)),
                        child: const Text('Повторить загрузку участников'),
                      ),
                    ),
                    data: (members) {
                      final participants = members.entries.toList();
                      return ListView.builder(
                        itemCount: participants.length + 1,
                        itemBuilder: (_, i) {
                          if (i == 0) {
                            return const ListTile(title: Text('Участники'));
                          }
                          final person = participants[i - 1];
                          return ListTile(
                            leading: const Icon(Icons.person_outline),
                            title: Text(
                              names[person.key == myNumber
                                      ? null
                                      : person.key] ??
                                  person.value,
                            ),
                            subtitle: Text('Абонент ${person.key}'),
                          );
                        },
                      );
                    },
                  ),
      ),
    );
  }
}
