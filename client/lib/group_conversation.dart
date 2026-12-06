import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'groups.dart';
import 'message_composer.dart';
import 'profiles.dart';
import 'chat.dart';

class GroupConversation extends ConsumerStatefulWidget {
  const GroupConversation(this.session, this.title, this.roster, {super.key});
  final GroupSession session;
  final String title;
  final WidgetBuilder roster;
  @override
  ConsumerState<GroupConversation> createState() => _GroupConversationState();
}

class _GroupConversationState extends ConsumerState<GroupConversation>
    with WidgetsBindingObserver {
  final text = TextEditingController();
  final scroll = ScrollController();
  int limit = 40;
  bool saving = false;
  String? failure;
  String? pendingId;
  String? pendingBody;
  String? marking;
  bool atNewest = true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scroll.addListener(_scrolled);
  }

  void _scrolled() {
    final latest = scroll.offset <= 8;
    if (latest != atNewest) setState(() => atNewest = latest);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scroll.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final store = ref.read(groupStoreProvider);
    final body = text.text.trim();
    if (saving || store == null || body.isEmpty) return;
    if (pendingBody != body) {
      pendingId = store.newId();
      pendingBody = body;
    }
    setState(() {
      saving = true;
      failure = null;
    });
    try {
      await store.send(widget.session, pendingId!, body);
      if (!mounted) return;
      if (text.text.trim() == body) text.clear();
      pendingId = null;
      pendingBody = null;
      if (scroll.hasClients) scroll.jumpTo(0);
    } catch (_) {
      if (mounted) {
        setState(() => failure = 'Не удалось отправить. Попробуйте ещё раз.');
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void observe(GroupEntry entry, GroupPost latest) {
    if (latest.sentAt == null ||
        entry.readId == latest.id ||
        marking == latest.id ||
        !atNewest ||
        ModalRoute.isCurrentOf(context) != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    marking = latest.id;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          !atNewest ||
          ModalRoute.isCurrentOf(context) != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        marking = null;
        return;
      }
      try {
        await ref.read(groupStoreProvider)?.markRead(widget.session, latest);
      } catch (_) {
        if (mounted && marking == latest.id) marking = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final entries = ref.watch(groupEntriesProvider);
    final entry = entries.value
        ?.where((e) => e.session == widget.session)
        .firstOrNull;
    final header = ref.watch(groupDetailsProvider(widget.session.id));
    final active =
        !entries.hasError &&
        entry != null &&
        header.value != null &&
        !header.hasError;
    final names = ref.watch(displayNamesProvider);
    final number = ref.watch(directChatProvider.select((s) => s.number));
    return Scaffold(
      appBar: AppBar(
        title: Text(header.value?.title ?? widget.title),
        actions: [
          if (active)
            IconButton(
              tooltip: 'Участники',
              icon: const Icon(Icons.group_outlined),
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: widget.roster)),
            ),
        ],
      ),
      body: !active
          ? const Center(child: Text('Группа недоступна'))
          : SafeArea(
              child: Column(
                children: [
                  Expanded(
                    child: ref
                        .watch(
                          groupHistoryProvider((
                            session: widget.session,
                            limit: limit,
                          )),
                        )
                        .when(
                          loading: () =>
                              const Center(child: CircularProgressIndicator()),
                          error: (_, _) => Center(
                            child: TextButton(
                              onPressed: () => ref.invalidate(
                                groupHistoryProvider((
                                  session: widget.session,
                                  limit: limit,
                                )),
                              ),
                              child: const Text('Повторить загрузку'),
                            ),
                          ),
                          data: (posts) {
                            if (posts.isEmpty) {
                              return const Center(
                                child: Text('Пока нет сообщений'),
                              );
                            }
                            observe(entry, posts.first);
                            return ListView.builder(
                              reverse: true,
                              controller: scroll,
                              itemCount:
                                  posts.length +
                                  (posts.length == limit ? 1 : 0),
                              itemBuilder: (_, i) {
                                if (i == posts.length) {
                                  return TextButton(
                                    onPressed: () =>
                                        setState(() => limit += 40),
                                    child: const Text('Ранние сообщения'),
                                  );
                                }
                                final post = posts[i];
                                final mine = post.sender == number;
                                final author =
                                    names[mine ? null : post.sender] ??
                                    post.author;
                                if (post.joined) {
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                      horizontal: 16,
                                    ),
                                    child: Text(
                                      '${post.body} · $author',
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                  );
                                }
                                final at = post.sentAt?.toDate().toLocal();
                                return Align(
                                  alignment: mine
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Card(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            author,
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelMedium,
                                          ),
                                          Text(post.body),
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (at != null)
                                                Text(
                                                  TimeOfDay.fromDateTime(at)
                                                      .format(context),
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .labelSmall,
                                                ),
                                              if (mine)
                                                Icon(
                                                  at == null
                                                      ? Icons.schedule
                                                      : Icons.done,
                                                  size: 15,
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: MessageComposer.maxWidth,
                    ),
                    child: const Divider(height: 1),
                  ),
                  if (failure != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        failure!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  MessageComposer(
                    controller: text,
                    sending: saving,
                    onSend: submit,
                  ),
                ],
              ),
            ),
    );
  }
}
