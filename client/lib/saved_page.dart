import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'localization.dart';
import 'avatar_editor.dart';
import 'avatars.dart';
import 'chat.dart';
import 'chat_file.dart';
import 'chat_history_list.dart';
import 'conversation_header.dart';
import 'deferred.dart';
import 'inbox_list.dart';
import 'link_draft.dart';
import 'message_bubble.dart';
import 'message_composer.dart';
import 'offline.dart';
import 'outbox.dart';
import 'photo_widgets.dart';
import 'photo_transfer.dart';
import 'queued_bubble.dart';
import 'room_transport.dart';
import 'saved_notes.dart';
import 'saved_covers.dart' show savedCoverId;
import 'winter.dart';

Future<bool?> _settings(BuildContext context, int owner) =>
    Navigator.of(context)
        .push(MaterialPageRoute<bool>(builder: (_) => _SavedSettings(owner)));

class SavedTile extends ConsumerWidget {
  const SavedTile(this.owner, this.preview, {super.key});
  final int owner;
  final String? preview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref.watch(savedProfileProvider(owner))['name'] as String;
    return ListTile(
      leading: InboxAvatar(
        AvatarId.saved(owner),
        fallback: const Icon(Icons.bookmark_outline),
      ),
      title: InboxTitle(
        'saved',
        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      subtitle: Text(
        preview ?? context.strings.privateNotes,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: InboxMenu(
        'saved',
        tooltip: context.strings.savedMessagesMenu,
        onProfile: () => _settings(context, owner),
      ),
      onTap: () =>
          Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => _SavedPage(owner))),
    );
  }
}

class _SavedSettings extends ConsumerStatefulWidget {
  const _SavedSettings(this.owner);
  final int owner;
  @override
  ConsumerState<_SavedSettings> createState() => _SavedSettingsState();
}

class _SavedSettingsState extends ConsumerState<_SavedSettings> {
  int get owner => widget.owner;
  late final String initial = ref.read(savedProfileProvider(owner))['name'];
  late final name = TextEditingController(text: initial);
  bool busy = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _change(bool hide) async {
    if (hide) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(strings.hideChat),
          content: Text(strings.yourNotesWillStayYouCanRestoreThe),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(strings.labelHide),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    if (ref.read(directChatProvider).number != owner) return;
    setState(() => busy = true);
    try {
      if (hide) {
        await ref.read(directChatProvider.notifier).hideChat('saved');
      } else if (name.text.trim() != initial) {
        await ref
            .read(deferredProvider(owner).notifier)
            .savedProfile('name', name.text.trim());
      }
      if (mounted) Navigator.pop(context, hide);
    } catch (_) {
      if (!mounted) return;
      setState(() => busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.couldNotChangeChatSettings)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(directChatProvider);
    if (chat.number != owner) return const Scaffold();
    final avatar = AvatarId.saved(owner);
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.chatSettings)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: MessageComposer.maxWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Center(
                  child: Avatar(
                    avatar,
                    size: 80,
                    fallback: const Icon(Icons.bookmark_outline, size: 64),
                  ),
                ),
                Center(
                  child: TextButton.icon(
                    icon: const Icon(Icons.add_a_photo_outlined),
                    label: Text(context.strings.changePhoto),
                    onPressed: busy
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => AvatarEditor(
                                id: avatar,
                                onSave: (bytes) => ref
                                    .read(deferredProvider(owner).notifier)
                                    .savedProfile(
                                      'photo',
                                      bytes == null ? '' : base64Encode(bytes),
                                    ),
                              ),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: name,
                  maxLength: 80,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: context.strings.chatName,
                    hintText: context.strings.savedMessages,
                    border: OutlineInputBorder(),
                  ),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.check),
                  onPressed: busy ? null : () => _change(false),
                  label: Text(context.strings.save),
                ),
                const SizedBox(height: 12),
                ListTile(
                  leading: const Icon(Icons.visibility_off_outlined),
                  title: Text(context.strings.hideFromList),
                  onTap: busy || chat.connection != Connection.online
                      ? null
                      : () => _change(true),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SavedPage extends ConsumerStatefulWidget {
  const _SavedPage(this.owner);
  final int owner;
  @override
  ConsumerState<_SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends ConsumerState<_SavedPage> {
  int get owner => widget.owner;
  late final draft = chatDraft(ref, saved: true);
  late final editor = chatDraft(ref, saved: true);
  LinkDraft get controller => edit == null ? draft : editor;
  SavedCardKey _card(Json row) =>
      (owner: owner, id: row['id'], revision: row['revision'] ?? 0);
  final scroll = ScrollController();
  final focus = FocusNode();
  int limit = historyPageSize;
  Json? edit, reply;
  bool busy = false;
  @override
  void dispose() {
    draft.dispose();
    editor.dispose();
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }

  void _select(Json? row, {bool editing = false}) {
    if (busy) return;
    editor.clear();
    setState(() {
      edit = editing ? row : null;
      reply = editing ? null : row;
      if (edit != null) {
        editor.text = edit!['text'];
        if (editor.url != null) {
          final previous = ref
              .read(savedCardProvider(_card(edit!)))
              .asData
              ?.value;
          if (previous != null && previous.text == editor.text) {
            editor.restorePreview(previous);
          }
        }
      }
    });
    if (row != null) focus.requestFocus();
  }

  Future<void> _cacheCard(
    OfflineStore? cache,
    SavedCardKey key,
    Json? card,
    SavedCardKey? previous,
  ) async {
    if (cache == null) return;
    try {
      await cache.writeNoteCard(key.owner, key.id, card);
      if (previous != null) {
        final old = savedCoverId(previous);
        await cache.disk.remove('link-$old');
        await cache.disk.remove('pending-cover-$old');
      }
    } catch (_) {
      // A full or unavailable cache must not prevent saving the note itself.
    }
  }

  Future<void> _send() async {
    final original = controller.text;
    final text = original.trim();
    if (text.isEmpty || busy) return;
    final target = edit;
    setState(() => busy = true);
    try {
      final id = target?['id'] as String? ?? const Uuid().v4();
      final revision = target == null
          ? 0
          : (target['revision'] as int? ?? 0) + 1;
      final card = controller.url == null ? null : await controller.resolve();
      if (!mounted) return;
      final cache = ref.read(offlineProvider);
      final key = (owner: owner, id: id, revision: revision);
      final previous = target == null ? null : _card(target);
      await ref.read(deferredProvider(owner).notifier).note(id, {
        'text': text,
        'time': target?['time'] ?? DateTime.now().microsecondsSinceEpoch,
        'revision': revision,
        'reply': target?['reply'] ?? reply?['id'],
      });
      if (card != null || target != null) {
        await _cacheCard(
          cache,
          key,
          card == null ? null : {...card.toJson(), 'revision': revision},
          previous,
        );
        if (!mounted) return;
        // A fast Firestore write can arrive before the local image is saved.
        if (card?.image != null) {
          final rows = ref
              .read(savedHistoryProvider((owner: owner, limit: limit)))
              .value;
          if (rows != null) {
            unawaited(
              ref
                  .read(photoSyncProvider)
                  ?.offerSavedCards(
                    rows.where((row) => row['id'] == id).toList(),
                  ),
            );
          }
        }
        ref.invalidate(savedCardProvider(key));
      }
      if (!mounted) return;
      if (controller.text == original) controller.clear();
      edit = null;
      reply = null;
      if (target == null && scroll.hasClients) scroll.jumpTo(0);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.couldNotSaveTheNote)));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(directChatProvider);
    if (chat.number != owner) return const Scaffold();
    final name = ref.watch(savedProfileProvider(owner))['name'] as String;
    final query = (owner: owner, limit: limit);
    final history = ref.watch(savedHistoryProvider(query));
    final notes = ref.watch(savedNotesProvider(query));
    final byId = {for (final row in notes) row['id']: row};
    final media = <String, QueuedMessage>{
      for (final job in ref.watch(outboxProvider(owner)))
        if (job.peer == owner && job.media && !byId.containsKey(job.id))
          job.id: job,
    };
    final rows = [
      ...notes,
      for (final job in media.values)
        <String, dynamic>{
          'id': job.id,
          'time': job.time.microsecondsSinceEpoch,
        },
    ]..sort((a, b) => (b['time'] as int).compareTo(a['time']));
    DateTime timeAt(int i) =>
        DateTime.fromMicrosecondsSinceEpoch(rows[i]['time']);
    Widget quote(Json? row) =>
        ReplyQuote(author: strings.you, body: row?['fileName'] ?? row?['text']);
    return Scaffold(
      appBar: ConversationHeader(
        title: name,
        avatar: AvatarId.saved(owner),
        icon: Icons.bookmark_outline,
        subtitle: context.strings.onlyYou,
        actions: [
          IconButton(
            tooltip: context.strings.chatSettings,
            icon: const Icon(Icons.more_vert),
            onPressed: () async {
              final hidden = await _settings(context, owner);
              if (context.mounted && hidden == true) Navigator.pop(context);
            },
          ),
        ],
      ),
      body: SeasonalBody(
        child: SafeArea(
          child: Column(
            children: [
              if (history.hasError)
                TextButton(
                  onPressed: () => ref.invalidate(savedHistoryProvider(query)),
                  child: Text(context.strings.couldNotLoadNotesRetry),
                ),
              Expanded(
                child: rows.isEmpty
                    ? Center(
                        child:
                            history.isLoading &&
                                chat.connection == Connection.online
                            ? const CircularProgressIndicator()
                            : Padding(
                                padding: EdgeInsets.all(24),
                                child: Text(
                                  context
                                      .strings
                                      .saveThoughtsLinksAndFilesHereOnlyYou,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                      )
                    : ChatHistoryList(
                        controller: scroll,
                        itemCount: rows.length,
                        timeAt: timeAt,
                        earlier: (history.value?.length ?? 0) < limit
                            ? null
                            : TextButton(
                                onPressed: () =>
                                    setState(() => limit += historyPageSize),
                                child: Text(context.strings.previousMessages),
                              ),
                        itemBuilder: (context, index) {
                          final row = rows[index];
                          final id = row['id'] as String;
                          if (media[id] case final job?) {
                            return QueuedBubble(
                              job,
                              owner,
                              context.strings.you,
                              null,
                              key: ValueKey(id),
                            );
                          }
                          return MessageBubble(
                            key: ValueKey(id),
                            mine: true,
                            author: context.strings.you,
                            saved: true,
                            savedCard: _card(row),
                            text: row['text'],
                            time: timeAt(index),
                            status: row['pending'] == true
                                ? MessageStatus.sending
                                : MessageStatus.sent,
                            edited: (row['revision'] ?? 0) > 0,
                            photoId: row['photoId'],
                            roundSeconds: row['roundSeconds'],
                            voiceSeconds: row['voiceSeconds'],
                            file: row['fileName'] == null
                                ? null
                                : ChatFile(row['fileName'], row['fileSize']),
                            quote: row['reply'] == null
                                ? null
                                : quote(byId[row['reply']]),
                            onReply: () => _select(row),
                            onEdit:
                                row['photoId'] != null ||
                                    row['unreadable'] == true
                                ? null
                                : () => _select(row, editing: true),
                            onDelete: () async {
                              final cache = ref.read(offlineProvider);
                              final key = _card(row);
                              await ref
                                  .read(deferredProvider(owner).notifier)
                                  .note(id, {
                                    'remove': true,
                                    'media': row['photoId'] != null,
                                  });
                              if (row['photoId'] == null) {
                                await _cacheCard(cache, key, null, key);
                              }
                              if (mounted &&
                                  (edit?['id'] == id || reply?['id'] == id)) {
                                _select(null);
                              }
                            },
                          );
                        },
                      ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: MessageComposer.maxWidth,
                ),
                child: MessageComposer(
                  controller: controller,
                  focusNode: focus,
                  sending: busy,
                  onSend: _send,
                  editing: edit != null,
                  reply: edit != null
                      ? Text(context.strings.editing)
                      : reply == null
                      ? null
                      : quote(reply),
                  onCancelReply: () => _select(null),
                  attachment: AttachPhoto(peer: owner),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
