import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'avatars.dart';
import 'avatar_editor.dart';
import 'deferred.dart';
import 'offline.dart';
import 'groups.dart';
import 'group_conversation.dart';
import 'inbox_list.dart';
import 'menu_label.dart';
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
    final names = ref.watch(displayNamesProvider);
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
                        secondary: Avatar(
                          AvatarId.user(peer),
                          fallback: const Icon(Icons.person_outline),
                        ),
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

Widget groupConversation(GroupSession session, String title) =>
    GroupConversation(
      session,
      title,
      (_) => _GroupMembersPage(session.id, title),
    );

class GroupTile extends ConsumerStatefulWidget {
  const GroupTile(
    this.entry, {
    required this.onOpen,
    this.queuedPreview,
    super.key,
  });
  final String? queuedPreview;
  final void Function(GroupSession, String) onOpen;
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
    final offline = ref.watch(groupStoreProvider) == null;
    final title = ref.watch(groupDetailsProvider(entry.id));
    final inviter = entry.inviter;
    final names = ref.watch(displayNamesProvider);
    if (title.hasError) {
      return ListTile(
        title: const Text('Не удалось загрузить группу'),
        trailing: IconButton(
          tooltip: 'Повторить',
          icon: const Icon(Icons.refresh),
          onPressed: () => ref.invalidate(groupDetailsProvider(entry.id)),
        ),
      );
    }
    if (title.hasValue && title.value == null) return const SizedBox.shrink();
    final label = title.value?.title;
    return ListTile(
      leading: InboxAvatar(
        entry.session == null ? null : AvatarId.group(entry.id),
        fallback: Icon(
          entry.id == newsGroupId
              ? Icons.campaign_outlined
              : Icons.groups_outlined,
        ),
      ),
      title: InboxTitle('group:${entry.id}', Text(label ?? 'Загрузка группы…')),
      trailing: entry.session == null || label == null
          ? null
          : InboxMenu(
              'group:${entry.id}',
              tooltip: 'Участники группы $label',
              onProfile: offline
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => _GroupMembersPage(entry.id, label),
                      ),
                    ),
            ),
      subtitle: inviter == null
          ? (entry.session == null
                ? null
                : _GroupPreview(entry, widget.queuedPreview))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Приглашает ${names[inviter] ?? 'абонент $inviter'}'),
                const Text(
                  'После вступления вы и участники группы появитесь друг у друга в контактах.',
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: offline || _saving || label == null
                          ? null
                          : () => _respond(true),
                      child: const Text('Принять'),
                    ),
                    TextButton(
                      onPressed: offline || _saving || label == null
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
          : () => widget.onOpen(entry.session!, label),
    );
  }
}

GroupPost? latestGroupPost(
  WidgetRef ref,
  GroupSession session,
  List<Json> changes,
) => ref
    .watch(groupHistoryProvider((session: session, limit: historyPageSize)))
    .value
    ?.map((p) => changes.applyPost(p, session.id))
    .whereType<GroupPost>()
    .firstOrNull;

class _GroupPreview extends ConsumerWidget {
  const _GroupPreview(this.entry, this.queued);
  final String? queued;
  final GroupEntry entry;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = entry.session!;
    final owner = ref.watch(directChatProvider.select((s) => s.number));
    final changes = owner == null
        ? const <Json>[]
        : ref.watch(deferredProvider(owner));
    final post = latestGroupPost(ref, session, changes);
    if (post == null) {
      return queued == null
          ? const SizedBox.shrink()
          : Text(queued!, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    final number = owner;
    final author =
        ref.watch(displayNamesProvider)[post.sender == number
            ? null
            : post.sender] ??
        post.author;
    final at = post.sentAt;
    final marker = changes.lookup('groupRead', session.id, session.id);
    final unread =
        at != null && !entry.hasRead(post) && marker?['post']['id'] != post.id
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
            queued ??
                (post.joined
                    ? '${post.body} · $author'
                    : '$author: ${post.body}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (unread > 0) Badge.count(count: unread),
      ],
    );
  }
}

class _GroupMembersPage extends ConsumerStatefulWidget {
  const _GroupMembersPage(this.id, this.title);
  final String id;
  final String title;
  @override
  ConsumerState<_GroupMembersPage> createState() => _GroupMembersPageState();
}

class _GroupMembersPageState extends ConsumerState<_GroupMembersPage> {
  bool saving = false;

  Future<void> apply(
    Future<void> Function(GroupStore) action, {
    bool close = false,
  }) async {
    final store = ref.read(groupStoreProvider);
    if (store == null || saving) return;
    setState(() => saving = true);
    try {
      await action(store);
      if (mounted && close) Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось изменить группу. Проверьте подключение и права владельца.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _hide() async {
    final confirmed = await confirm(
      'Скрыть группу?',
      'Скрыть',
      explanation:
          'Вы останетесь в группе. Чат вернётся при новом входящем '
          'сообщении. Его также можно вернуть в настройках.',
    );
    if (!confirmed || !mounted) return;
    setState(() => saving = true);
    try {
      await ref
          .read(directChatProvider.notifier)
          .hideChat('group:${widget.id}');
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (_) {
      if (!mounted) return;
      setState(() => saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось скрыть группу. Проверьте подключение.'),
        ),
      );
    }
  }

  Future<bool> confirm(
    String question,
    String action, {
    String? explanation,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(question),
          content: explanation == null ? null : Text(explanation),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> manage(
    String action,
    String title,
    Map<int, String?> members,
  ) async {
    if (action == 'photo') {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => AvatarEditor(id: AvatarId.group(widget.id)),
        ),
      );
    } else if (action == 'delete') {
      if (await confirm(
            'Удалить группу «$title» и её переписку у всех участников?',
            'Удалить',
          ) &&
          mounted) {
        await apply((store) => store.deleteGroup(widget.id), close: true);
      }
    } else if (action == 'rename') {
      var draft = title;
      final name = await showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: const Text('Название группы'),
            content: TextFormField(
              initialValue: title,
              autofocus: true,
              onChanged: (s) => update(() => draft = s),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: validGroupName(draft) && draft.trim() != title
                    ? () => Navigator.pop(ctx, draft.trim())
                    : null,
                child: const Text('Сохранить'),
              ),
            ],
          ),
        ),
      );
      if (name != null && mounted) {
        await apply((store) => store.rename(widget.id, name));
      }
    } else {
      final names = ref.read(displayNamesProvider);
      final contacts = ref
          .read(directChatProvider)
          .contacts
          .where((n) => !members.containsKey(n))
          .toList();
      final peer = await showDialog<int>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(
            widget.id == newsGroupId
                ? 'Добавить абонента'
                : 'Пригласить абонента',
          ),
          children: [
            if (contacts.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Все ваши контакты уже в группе или приглашены.'),
              ),
            for (final n in contacts)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, n),
                child: Row(
                  children: [
                    Avatar(
                      AvatarId.user(n),
                      fallback: const Icon(Icons.person_outline),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(names[n] ?? 'Абонент $n')),
                  ],
                ),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx),
              child: const MenuLabel(Icons.close, 'Отмена'),
            ),
          ],
        ),
      );
      if (peer != null && mounted) {
        await apply((store) => store.invite(widget.id, peer));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final details = ref.watch(groupDetailsProvider(widget.id)).value;
    final names = ref.watch(displayNamesProvider);
    final number = ref.watch(directChatProvider.select((s) => s.number));
    final owner = details != null && details.owner == number;
    final news = widget.id == newsGroupId;
    final active =
        details != null &&
        (ref
                .watch(groupEntriesProvider)
                .value
                ?.any((e) => e.id == widget.id && e.session != null) ??
            false);
    final key = (id: widget.id, owner: owner);
    final roster = active ? ref.watch(groupRosterProvider(key)) : null;
    final members = roster?.asData?.value;
    return Scaffold(
      appBar: AppBar(
        title: Text(details?.title ?? widget.title),
        actions: [
          if (owner && active && members != null)
            PopupMenuButton<String>(
              tooltip: 'Управление группой',
              enabled: !saving,
              onSelected: (a) => manage(a, details.title, members),
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'photo',
                  child: MenuLabel(Icons.add_a_photo_outlined, 'Изменить фото'),
                ),
                PopupMenuItem(
                  value: 'invite',
                  child: MenuLabel(
                    Icons.person_add_outlined,
                    news ? 'Добавить абонента' : 'Пригласить абонента',
                  ),
                ),
                if (!news)
                  const PopupMenuItem(
                    value: 'rename',
                    child: MenuLabel(Icons.edit_outlined, 'Переименовать'),
                  ),
                if (!news)
                  const PopupMenuItem(
                    value: 'delete',
                    child: MenuLabel(Icons.delete_outline, 'Удалить группу'),
                  ),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: !active
            ? const Center(child: Text('Группа недоступна'))
            : roster!.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => Center(
                  child: TextButton(
                    onPressed: () => ref.invalidate(groupRosterProvider(key)),
                    child: const Text('Повторить загрузку участников'),
                  ),
                ),
                data: (people) => ListView(
                  children: [
                    Center(
                      child: Avatar(
                        AvatarId.group(widget.id),
                        size: 88,
                        fallback: CircleAvatar(
                          radius: 44,
                          child: Icon(
                            news
                                ? Icons.campaign_outlined
                                : Icons.groups_outlined,
                            size: 44,
                          ),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.visibility_off_outlined),
                      label: const Text('Скрыть из списка'),
                      onPressed: saving ? null : _hide,
                    ),
                    ListTile(
                      title: Text(
                        news && !owner ? 'Администратор' : 'Участники',
                      ),
                    ),
                    for (final person in people.entries)
                      Builder(
                        builder: (_) {
                          final label =
                              names[person.key == number ? null : person.key] ??
                              person.value ??
                              'Абонент ${person.key}';
                          final pending = person.value == null;
                          return ListTile(
                            leading: pending
                                ? const Icon(Icons.schedule)
                                : Avatar(
                                    AvatarId.user(person.key),
                                    fallback: const Icon(Icons.person_outline),
                                  ),
                            title: Text(label),
                            subtitle: Text(
                              [
                                if (label != 'Абонент ${person.key}')
                                  'Абонент ${person.key}',
                                if (pending) 'Приглашение отправлено',
                              ].join(' · '),
                            ),
                            trailing: owner && person.key != number
                                ? IconButton(
                                    tooltip: pending
                                        ? 'Отозвать приглашение'
                                        : 'Удалить участника',
                                    icon: const Icon(
                                      Icons.person_remove_outlined,
                                    ),
                                    onPressed: saving
                                        ? null
                                        : () async {
                                            if (await confirm(
                                                  pending
                                                      ? 'Отозвать приглашение для «$label»?'
                                                      : 'Удалить «$label» из группы?',
                                                  pending
                                                      ? 'Отозвать'
                                                      : 'Удалить',
                                                ) &&
                                                mounted) {
                                              await apply(
                                                (store) => store.removeMember(
                                                  widget.id,
                                                  person.key,
                                                  pending: pending,
                                                ),
                                              );
                                            }
                                          },
                                  )
                                : null,
                          );
                        },
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
