import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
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
          _error = strings.couldNotCreateTheGroupCheckYourConnection;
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
        title: Text(context.strings.newGroup),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed:
                  !_saving && validTitle && guests.isNotEmpty && store != null
                  ? () => _create(store, guests)
                  : null,
              child: Text(
                _saving ? context.strings.creating : context.strings.create,
              ),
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
                          labelText: context.strings.groupName,
                          errorText:
                              _title.text.trim().isNotEmpty && !validTitle
                              ? context.strings.shortenTheGroupName
                              : null,
                        ),
                      ),
                      if (_error != null) Text(_error!),
                      if (contacts.isEmpty)
                        ListTile(
                          title: Text(context.strings.addAContactByQrCodeFirst),
                        ),
                      if (guests.length == maxInitialGuests)
                        Text(context.strings.youCanInviteUpTo8ContactsWhen),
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
                        title: Text(
                          names[peer] ??
                              context.strings.contactNumberLabel(peer),
                        ),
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
          SnackBar(
            content: Text(strings.couldNotRespondCheckYourConnectionAndMake),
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
        title: Text(context.strings.couldNotLoadTheGroup),
        trailing: IconButton(
          tooltip: context.strings.labelRetry,
          icon: const Icon(Icons.refresh),
          onPressed: () => ref.invalidate(groupDetailsProvider(entry.id)),
        ),
      );
    }
    if (title.hasValue && title.value == null) return const SizedBox.shrink();
    final rawTitle = title.value?.title;
    final label = rawTitle == null ? null : groupLabel(entry.id, rawTitle);
    return ListTile(
      leading: InboxAvatar(
        entry.session == null ? null : AvatarId.group(entry.id),
        fallback: Icon(
          entry.id == newsGroupId
              ? Icons.campaign_outlined
              : Icons.groups_outlined,
        ),
      ),
      title: InboxTitle(
        'group:${entry.id}',
        Text(label ?? context.strings.loadingGroup),
      ),
      trailing: entry.session == null || label == null
          ? null
          : InboxMenu(
              'group:${entry.id}',
              tooltip: context.strings.membersOf(label),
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
                Text(
                  context.strings.invitedBy(
                    names[inviter] ?? strings.invitingContact(inviter),
                  ),
                ),
                Text(context.strings.whenYouJoinYouAndTheGroupMembers),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: offline || _saving || label == null
                          ? null
                          : () => _respond(true),
                      child: Text(context.strings.accept),
                    ),
                    TextButton(
                      onPressed: offline || _saving || label == null
                          ? null
                          : () => _respond(false),
                      child: Text(context.strings.decline),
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
        post.displayAuthor;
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
                    ? '${post.displayBody} · $author'
                    : '$author: ${post.displayBody}'),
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
          SnackBar(
            content: Text(strings.couldNotUpdateTheGroupCheckYourConnection),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _hide() async {
    final confirmed = await confirm(
      strings.hideGroup,
      strings.labelHide,
      explanation: strings.hideGroupInfo,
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
        SnackBar(
          content: Text(strings.couldNotHideTheGroupCheckYourConnection),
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
              child: Text(strings.cancel),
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
            strings.confirmDeleteGroup(title),
            strings.labelDelete,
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
            title: Text(strings.groupName),
            content: TextFormField(
              initialValue: title,
              autofocus: true,
              onChanged: (s) => update(() => draft = s),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: validGroupName(draft) && draft.trim() != title
                    ? () => Navigator.pop(ctx, draft.trim())
                    : null,
                child: Text(strings.save),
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
                ? strings.addContact
                : strings.inviteContact,
          ),
          children: [
            if (contacts.isEmpty)
              Padding(
                padding: EdgeInsets.all(16),
                child: Text(strings.allYourContactsAreAlreadyMembersOrHave),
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
                    Expanded(
                      child: Text(names[n] ?? strings.contactNumberLabel(n)),
                    ),
                  ],
                ),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx),
              child: MenuLabel(Icons.close, strings.cancel),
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
        title: Text(groupLabel(widget.id, details?.title ?? widget.title)),
        actions: [
          if (owner && active && members != null)
            PopupMenuButton<String>(
              tooltip: context.strings.manageGroup,
              enabled: !saving,
              onSelected: (a) => manage(a, details.title, members),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'photo',
                  child: MenuLabel(
                    Icons.add_a_photo_outlined,
                    context.strings.changePhoto,
                  ),
                ),
                PopupMenuItem(
                  value: 'invite',
                  child: MenuLabel(
                    Icons.person_add_outlined,
                    news
                        ? context.strings.addContact
                        : context.strings.inviteContact,
                  ),
                ),
                PopupMenuItem(
                  value: 'rename',
                  child: MenuLabel(Icons.edit_outlined, context.strings.rename),
                ),
                if (!news)
                  PopupMenuItem(
                    value: 'delete',
                    child: MenuLabel(
                      Icons.delete_outline,
                      context.strings.deleteGroup,
                    ),
                  ),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: !active
            ? Center(child: Text(context.strings.groupUnavailable))
            : roster!.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => Center(
                  child: TextButton(
                    onPressed: () => ref.invalidate(groupRosterProvider(key)),
                    child: Text(context.strings.reloadMembers),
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
                      label: Text(context.strings.hideFromList),
                      onPressed: saving ? null : _hide,
                    ),
                    ListTile(
                      title: Text(
                        news && !owner
                            ? context.strings.administrator
                            : context.strings.members,
                      ),
                    ),
                    for (final person in people.entries)
                      Builder(
                        builder: (_) {
                          final label =
                              names[person.key == number ? null : person.key] ??
                              memberLabel(person.key, person.value);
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
                                if (label !=
                                    context.strings.contactNumberLabel(
                                      person.key,
                                    ))
                                  context.strings.contactNumberLabel(
                                    person.key,
                                  ),
                                if (pending) context.strings.invitationSent,
                              ].join(' · '),
                            ),
                            trailing: owner && person.key != number
                                ? IconButton(
                                    tooltip: pending
                                        ? context.strings.revokeInvitation
                                        : context.strings.removeMember,
                                    icon: const Icon(
                                      Icons.person_remove_outlined,
                                    ),
                                    onPressed: saving
                                        ? null
                                        : () async {
                                            if (await confirm(
                                                  pending
                                                      ? context.strings
                                                            .confirmRevoke(
                                                              label,
                                                            )
                                                      : context.strings
                                                            .confirmRemoveMember(
                                                              label,
                                                            ),
                                                  pending
                                                      ? context.strings.revoke
                                                      : context
                                                            .strings
                                                            .labelDelete,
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
