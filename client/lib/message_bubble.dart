import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'appearance.dart';
import 'avatars.dart';
import 'chat_file.dart';
import 'document_tile.dart';
import 'menu_label.dart';
import 'spectrum_theme.dart';
import 'room_transport.dart';
import 'photo_transfer.dart';
import 'photo_widgets.dart';
import 'link_widgets.dart';
import 'links.dart';
import 'saved_notes.dart';

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.status, required this.ink});
  final MessageStatus status;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    final (icon, label) = switch (status) {
      MessageStatus.failed => (Icons.error_outline, context.strings.notSent),
      MessageStatus.sending => (Icons.schedule, context.strings.sending),
      MessageStatus.sent => (Icons.done, context.strings.sent),
      MessageStatus.delivered => (Icons.done_all, context.strings.delivered),
      MessageStatus.read => (Icons.done_all, context.strings.labelRead),
    };
    const cyan = Color(0xFF00FFFF);
    final fill = Theme.of(context).colorScheme.primaryContainer;
    final readColor = contrastRatio(cyan, fill) >= 3 ? cyan : readableInk(fill);
    return Icon(
      icon,
      semanticLabel: label,
      size: 16,
      color: status == MessageStatus.failed
          ? Theme.of(context).colorScheme.error
          : status == MessageStatus.read
          ? readColor
          : ink.withValues(alpha: .65),
    );
  }
}

class ReplyQuote extends ConsumerWidget {
  const ReplyQuote({
    this.author,
    this.body,
    this.linkId,
    this.loading = false,
    super.key,
  });

  final String? linkId;
  final String? author;
  final String? body;
  final bool loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final link = linkId == null
        ? null
        : ref.watch(linkContentProvider(linkId!)).value;
    final ink =
        DefaultTextStyle.of(context).style.color ??
        Theme.of(context).colorScheme.onSurface;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: ink);
    return Container(
      decoration: BoxDecoration(
        color: ink.withValues(alpha: .08),
        border: Border(left: BorderSide(color: ink, width: 3)),
      ),
      padding: const EdgeInsets.all(5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (author != null)
            Text(
              author!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style?.copyWith(fontWeight: FontWeight.bold),
            ),
          Text(
            loading
                ? context.strings.loadingMessage
                : link?.text ?? body ?? context.strings.messageUnavailable,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ],
      ),
    );
  }
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.text,
    required this.time,
    required this.mine,
    required this.author,
    this.groupSender,
    required this.status,
    this.photoId,
    this.file,
    this.linkId,
    this.roundSeconds,
    this.voiceSeconds,
    this.onDelete,
    this.onEdit,
    this.queued = false,
    this.saved = false,
    this.savedCard,
    this.edited = false,
    this.reactions,
    this.onReply,
    this.quote,
  });
  final String? photoId;
  final ChatFile? file;
  final String? linkId;
  final int? roundSeconds;
  final int? voiceSeconds;
  final Future<void> Function()? onDelete;
  final VoidCallback? onEdit;
  final bool queued;
  final bool saved;
  final SavedCardKey? savedCard;
  final bool edited;
  final Widget? reactions;
  final VoidCallback? onReply;
  final Widget? quote;

  Future<void> confirmDeletion(BuildContext context) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          saved
              ? context.strings.deleteNote
              : queued
              ? context.strings.removeFromQueue
              : context.strings.deleteForEveryone,
        ),
        content: Text(
          saved
              ? context.strings.thisNoteWillBeDeletedFromAllYour
              : queued
              ? context.strings.thisMessageWillBeRemovedFromTheQueue
              : file != null
              ? context.strings.theFileWillBeRemovedFromTheChat
              : voiceSeconds != null
              ? context.strings.theVoiceMessageWillBeDeletedForEveryone
              : roundSeconds != null
              ? context.strings.theVideoMessageWillBeDeletedForEveryone
              : photoId == null
              ? context.strings.theMessageWillBeDeletedForEveryoneIn
              : context.strings.thePhotoWillBeRemovedFromTheChat,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(context.strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(
              saved
                  ? context.strings.labelDelete
                  : queued
                  ? context.strings.cancelSending
                  : context.strings.deleteForEveryoneDetail,
            ),
          ),
        ],
      ),
    );
    if (accepted != true || !context.mounted) return;
    try {
      await onDelete!();
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.strings.couldNotDeleteTheMessageTryAgain),
          ),
        );
      }
    }
  }

  final MessageStatus? status;
  final String author;
  final int? groupSender;
  final String text;
  final DateTime? time;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const menuSize = Size(44, 25);
    final hasMenu = mine && onDelete != null;
    final at = time;
    final label = at == null
        ? author
        : '$author · ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    // Never fetch an old note's URL when opening history. Its own text
    // remains the source of the destination even without a cached cover.
    final note = saved && photoId == null
        ? LinkContent(text, saved: true)
        : null;
    final isPhoto = photoId != null && voiceSeconds == null && file == null;
    final incoming = Theme.of(context).extension<ChatBubbleTheme>()?.incoming;
    final ink = isPhoto
        ? colors.onSurface
        : mine
        ? colors.onPrimaryContainer
        : incoming == null
        ? colors.onSurface
        : readableInk(incoming);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: .84,
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: isPhoto
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(5, 0, 5, 5),
            decoration: isPhoto
                ? null
                : BoxDecoration(
                    color: mine
                        ? colors.primaryContainer
                        : incoming ?? colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: mine
                          ? colors.primaryContainer
                          : colors.outlineVariant,
                    ),
                  ),
            child: Stack(
              alignment: Alignment.topRight,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (groupSender case final sender? when !mine)
                          Avatar(
                            AvatarId.user(sender),
                            size: 24,
                            photoPadding: const EdgeInsets.fromLTRB(0, 2, 5, 3),
                            fallback: const SizedBox.shrink(),
                          ),
                        Flexible(
                          child: Padding(
                            // The frame contributes one pixel to the top inset.
                            padding: EdgeInsets.only(
                              top: isPhoto ? 5 : 4,
                              bottom: 5,
                            ),
                            child: Text(
                              edited
                                  ? context.strings.editedLabel(label)
                                  : label,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: ink),
                            ),
                          ),
                        ),
                        if (status != null)
                          Padding(
                            padding: const EdgeInsets.only(left: 4, top: 4),
                            child: _StatusIcon(status: status!, ink: ink),
                          ),
                        if (hasMenu)
                          SizedBox.fromSize(size: menuSize)
                        else if (!mine && onReply != null)
                          IconButton(
                            tooltip: context.strings.reply,
                            onPressed: onReply,
                            color: ink,
                            iconSize: 19,
                            padding: EdgeInsets.zero,
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            constraints: const BoxConstraints.tightFor(
                              width: 44,
                              height: 25,
                            ),
                            icon: const Icon(Icons.reply),
                          ),
                      ],
                    ),
                    if (quote != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: DefaultTextStyle.merge(
                          style: TextStyle(color: ink),
                          child: quote!,
                        ),
                      ),
                    if (linkId != null)
                      LinkTile(
                        linkId!,
                        mine: mine,
                        ink: ink,
                        key: ValueKey(linkId),
                      )
                    else if (file != null && photoId != null)
                      DocumentTile(
                        photoId!,
                        file!,
                        mine: mine && !saved,
                        ink: ink,
                        sentAt: time,
                        key: ValueKey(photoId),
                      )
                    else if (photoId != null)
                      PhotoTile(
                        photoId!,
                        mine: mine && !saved,
                        roundSeconds: roundSeconds,
                        voiceSeconds: voiceSeconds,
                        ink: ink,
                      )
                    else if (note != null && note.links.isNotEmpty)
                      Consumer(
                        builder: (context, ref, _) {
                          final card = savedCard == null
                              ? null
                              : ref
                                    .watch(savedCardProvider(savedCard!))
                                    .asData
                                    ?.value;
                          return LinkCard(
                            card != null && card.text == text ? card : note,
                            ink: ink,
                          );
                        },
                      )
                    else
                      SelectionArea(
                        child: Text(text, style: TextStyle(color: ink)),
                      ),
                    if (reactions case final controls?)
                      DefaultTextStyle.merge(
                        style: TextStyle(color: ink),
                        child: controls,
                      ),
                  ],
                ),
                // Reserve the tap target in the header, but align the menu to
                // the bubble when the message or its quote is wider.
                if (hasMenu)
                  PopupMenuButton<String>(
                    tooltip: context.strings.messageActions,
                    onSelected: (action) {
                      if (action == 'reply') {
                        onReply?.call();
                      } else if (action == 'edit') {
                        onEdit?.call();
                      } else {
                        confirmDeletion(context);
                      }
                    },
                    itemBuilder: (_) => [
                      if (saved && onReply != null)
                        PopupMenuItem(
                          value: 'reply',
                          child: MenuLabel(Icons.reply, context.strings.reply),
                        ),
                      if (onEdit != null)
                        PopupMenuItem(
                          value: 'edit',
                          child: MenuLabel(
                            Icons.edit_outlined,
                            context.strings.edit,
                          ),
                        ),
                      PopupMenuItem(
                        value: 'delete',
                        child: MenuLabel(
                          Icons.delete_outline,
                          context.strings.labelDelete,
                        ),
                      ),
                    ],
                    child: SizedBox.fromSize(
                      size: menuSize,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Icon(Icons.more_vert, size: 18, color: ink),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
