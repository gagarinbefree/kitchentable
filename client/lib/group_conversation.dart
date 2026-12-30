import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'groups.dart';
import 'avatars.dart';
import 'video_calls.dart';
import 'outbox.dart';
import 'queued_bubble.dart';
import 'chat_history_list.dart';
import 'conversation_header.dart';
import 'link_draft.dart';
import 'edit_composer.dart';
import 'message_edit.dart';
import 'message_reactions.dart';
import 'secure_messages.dart';
import 'message_bubble.dart';
import 'message_composer.dart';
import 'photo_widgets.dart';
import 'room_transport.dart';
import 'profiles.dart';
import 'winter.dart';
import 'chat.dart';
import 'deferred.dart';
import 'offline.dart';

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
  late final text = chatDraft(ref);
  final scroll = ScrollController();
  int limit = historyPageSize;
  bool saving = false;
  String? failure;
  String? replyTo;
  ComposerTarget? editing;
  final focus = FocusNode();
  String? marking;
  Timer? _readRetry;
  int _retrySeconds = 1;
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
    editing?.close();
    _readRetry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    scroll.dispose();
    text.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final body = text.text.trim();
    if (saving || body.isEmpty) return;
    setState(() {
      saving = true;
      failure = null;
    });
    try {
      await text.send(ref, session: widget.session, replyTo: replyTo);
      if (!mounted) return;
      if (text.text.trim() == body) text.clear();
      replyTo = null;
      if (scroll.hasClients) scroll.jumpTo(0);
    } catch (_) {
      if (mounted) {
        setState(() => failure = strings.couldNotSendTryAgain);
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void observe(GroupEntry entry, GroupPost latest) {
    if (latest.sentAt == null ||
        entry.hasRead(latest) ||
        marking == latest.id ||
        !atNewest ||
        ModalRoute.isCurrentOf(context) != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _readRetry?.cancel();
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
        final store = ref.read(groupStoreProvider);
        final owner = ref.read(directChatProvider).number;
        if (store == null && owner != null) {
          await ref
              .read(deferredProvider(owner).notifier)
              .groupRead(widget.session, latest);
        } else {
          await store?.markRead(widget.session, latest);
        }
        if (mounted && marking == latest.id) _retrySeconds = 1;
      } on FirebaseException catch (error) {
        if (!mounted || marking != latest.id) return;
        const transient = {
          'unavailable',
          'deadline-exceeded',
          'aborted',
          'internal',
          'cancelled',
          'unknown',
        };
        if (transient.contains(error.code)) {
          _readRetry = Timer(Duration(seconds: _retrySeconds), () {
            if (mounted && marking == latest.id) setState(() => marking = null);
          });
          _retrySeconds = (_retrySeconds * 2).clamp(1, 30);
        } else {
          marking = null;
        }
      } catch (_) {
        if (mounted && marking == latest.id) marking = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final online = ref.watch(
      directChatProvider.select((s) => s.connection == Connection.online),
    );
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
    final news = widget.session.id == newsGroupId;
    final readOnly = news && number != administratorNumber;
    final pending = number == null
        ? const <QueuedMessage>[]
        : ref
              .watch(outboxProvider(number))
              .reversed
              .where(
                (job) =>
                    job.group == widget.session.id &&
                    job.session.joinedAt == widget.session.joinedAt,
              )
              .toList();
    final history = active
        ? ref.watch(
            groupHistoryProvider((session: widget.session, limit: limit)),
          )
        : null;
    final changes = number == null
        ? const <Json>[]
        : ref.watch(deferredProvider(number));
    final posts = (history?.value ?? const <GroupPost>[])
        .map((post) => changes.applyPost(post, widget.session.id))
        .whereType<GroupPost>()
        .toList();
    final sources = {for (final post in posts) post.id: post};
    ReplyQuote quote(WidgetRef scope, String id) {
      var source = sources[id];
      if (source == null && posts.length == limit) {
        final older = scope.watch(
          groupSourceProvider((session: widget.session, id: id)),
        );
        if (older.isLoading) return const ReplyQuote(loading: true);
        source = older.asData?.value;
      }
      if (source == null || source.joined) return const ReplyQuote();
      return ReplyQuote(
        author:
            names[source.sender == number ? null : source.sender] ??
            source.displayAuthor,
        linkId: source.linkId,
        body:
            source.file?.name ??
            (source.voiceSeconds != null
                ? strings.voiceMessage
                : source.roundSeconds != null
                ? strings.videoMessage
                : source.photoId == null
                ? source.displayBody
                : strings.photo),
      );
    }

    final draftQuote = replyTo == null || !active ? null : quote(ref, replyTo!);
    return Scaffold(
      appBar: ConversationHeader(
        avatar: AvatarId.group(widget.session.id),
        title: groupLabel(
          widget.session.id,
          header.value?.title ?? widget.title,
        ),
        subtitle: online ? context.strings.online : context.strings.connecting,
        icon: news ? Icons.campaign_outlined : Icons.groups_outlined,
        actions: [
          if (active && online && number != null && !news)
            IconButton(
              tooltip: context.strings.groupVideoCall,
              icon: const Icon(Icons.videocam),
              onPressed: () => ref
                  .read(videoProvider)
                  .dialGroup(widget.session.id, header.value!.title, number),
            ),
          if (active && online)
            IconButton(
              tooltip: context.strings.members,
              icon: const Icon(Icons.group_outlined),
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: widget.roster)),
            ),
        ],
      ),
      body: !active
          ? Center(child: Text(context.strings.groupUnavailable))
          : SeasonalBody(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: MessageComposer.maxWidth,
                  ),
                  child: Column(
                    children: [
                      Expanded(
                        child: history!.when(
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
                              child: Text(context.strings.retryLoading),
                            ),
                          ),
                          data: (raw) {
                            if (posts.isEmpty && pending.isEmpty) {
                              return Center(
                                child: Text(context.strings.emptyGroup),
                              );
                            }
                            if (posts.isNotEmpty) observe(entry, posts.first);
                            return ChatHistoryList(
                              controller: scroll,
                              itemCount: posts.length + pending.length,
                              timeAt: (i) => i < pending.length
                                  ? pending[i].time
                                  : posts[i - pending.length].sentAt?.toDate(),
                              earlier:
                                  raw.length == limit &&
                                      (online ||
                                          (ref
                                                      .watch(
                                                        groupArchiveProvider,
                                                      )
                                                      .posts[widget.session]
                                                      ?.length ??
                                                  0) >
                                              limit)
                                  ? TextButton(
                                      onPressed: () => setState(
                                        () => limit += historyPageSize,
                                      ),
                                      child: Text(
                                        context.strings.earlierMessages,
                                      ),
                                    )
                                  : null,
                              itemBuilder: (_, i) {
                                if (i < pending.length) {
                                  final job = pending[i];
                                  return QueuedBubble(
                                    job,
                                    number!,
                                    names[null] ?? widget.session.name,
                                    job.reply == null
                                        ? null
                                        : Consumer(
                                            builder: (_, scope, _) =>
                                                quote(scope, job.reply!),
                                          ),
                                    onEdit: saving || editing != null
                                        ? null
                                        : (target) => setState(() {
                                            failure = null;
                                            editing = target;
                                          }),
                                    key: ValueKey(job.id),
                                  );
                                }
                                final post = posts[i - pending.length];
                                final mine = post.sender == number;
                                final author =
                                    names[mine ? null : post.sender] ??
                                    post.displayAuthor;
                                if (post.joined) {
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                      horizontal: 16,
                                    ),
                                    child: Text(
                                      '${post.displayBody} · $author',
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                  );
                                }
                                final at = post.sentAt?.toDate().toLocal();
                                final status =
                                    at == null ||
                                        changes.lookup(
                                              'edit',
                                              post.id,
                                              widget.session.id,
                                            ) !=
                                            null
                                    ? MessageStatus.sending
                                    : MessageStatus.sent;
                                return MessageBubble(
                                  reactions:
                                      at != null &&
                                          number != null &&
                                          (!mine || post.reactions.isNotEmpty)
                                      ? MessageReactions(
                                          key: ValueKey(post.id),
                                          id: post.id,
                                          group: widget.session.id,
                                          viewer: number,
                                          mine: mine,
                                          votes: post.reactions,
                                        )
                                      : null,
                                  text: post.displayBody,
                                  photoId: post.photoId,
                                  file: post.file,
                                  linkId: post.linkId,
                                  roundSeconds: post.roundSeconds,
                                  voiceSeconds: post.voiceSeconds,
                                  quote: post.replyTo == null
                                      ? null
                                      : Consumer(
                                          builder: (_, scope, _) =>
                                              quote(scope, post.replyTo!),
                                        ),
                                  edited: post.revision > 0,
                                  onEdit:
                                      mine &&
                                          post.photoId == null &&
                                          at != null &&
                                          !saving &&
                                          editing == null &&
                                          !(post.encrypted &&
                                              post.body == unreadableMessage)
                                      ? () => setState(() {
                                          failure = null;
                                          editing = EditTarget.groupPost(
                                            widget.session.id,
                                            post,
                                          );
                                        })
                                      : null,
                                  onReply:
                                      !readOnly &&
                                          !mine &&
                                          !saving &&
                                          editing == null &&
                                          at != null
                                      ? () {
                                          setState(() => replyTo = post.id);
                                          focus.requestFocus();
                                        }
                                      : null,
                                  onDelete: mine && at != null
                                      ? () => online
                                            ? ref
                                                  .read(
                                                    directChatProvider.notifier,
                                                  )
                                                  .deleteMessage(
                                                    post.id,
                                                    group: widget.session.id,
                                                  )
                                            : ref
                                                  .read(
                                                    deferredProvider(number!)
                                                        .notifier,
                                                  )
                                                  .delete(
                                                    post.id,
                                                    group: widget.session.id,
                                                  )
                                      : null,
                                  time: at,
                                  author: author,
                                  groupSender: post.sender,
                                  mine: mine,
                                  status: mine ? status : null,
                                );
                              },
                            );
                          },
                        ),
                      ),
                      const Divider(height: 1),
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
                      if (readOnly)
                        SafeArea(
                          top: false,
                          child: Padding(
                            padding: EdgeInsets.all(14),
                            child: Text(
                              context.strings.onlyTheAdministratorCanPost,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      else if (editing case final edit?)
                        EditComposer(edit, () {
                          edit.close();
                          setState(() => editing = null);
                        })
                      else
                        MessageComposer(
                          attachment: AttachPhoto(group: widget.session.id),
                          controller: text,
                          focusNode: focus,
                          reply: draftQuote,
                          onCancelReply: saving
                              ? null
                              : () => setState(() => replyTo = null),
                          sending:
                              saving ||
                              (replyTo != null && draftQuote?.body == null),
                          onSend: submit,
                        ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
