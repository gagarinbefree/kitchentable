import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'chat_file.dart';
import 'document_tile.dart';
import 'spectrum_theme.dart';
import 'room_transport.dart';
import 'photo_widgets.dart';
import 'link_widgets.dart';

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.status, required this.ink});
  final MessageStatus status;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    final (icon, label) = switch (status) {
      MessageStatus.sending => (Icons.schedule, 'Отправляется'),
      MessageStatus.sent => (Icons.done, 'Отправлено'),
      MessageStatus.delivered => (Icons.done_all, 'Доставлено'),
      MessageStatus.read => (Icons.done_all, 'Прочитано'),
    };
    const cyan = Color(0xFF00FFFF);
    final fill = Theme.of(context).colorScheme.primaryContainer;
    final readColor = contrastRatio(cyan, fill) >= 3 ? cyan : readableInk(fill);
    return Icon(
      icon,
      semanticLabel: label,
      size: 16,
      color: status == MessageStatus.read
          ? readColor
          : ink.withValues(alpha: .65),
    );
  }
}

class ReplyQuote extends StatelessWidget {
  const ReplyQuote({this.author, this.body, this.loading = false, super.key});

  final String? author;
  final String? body;
  final bool loading;

  @override
  Widget build(BuildContext context) {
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
            loading ? 'Загрузка сообщения…' : body ?? 'Сообщение недоступно',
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
    required this.status,
    this.photoId,
    this.file,
    this.linkId,
    this.roundSeconds,
    this.voiceSeconds,
    this.onDelete,
    this.onReply,
    this.quote,
  });
  final String? photoId;
  final ChatFile? file;
  final String? linkId;
  final int? roundSeconds;
  final int? voiceSeconds;
  final Future<void> Function()? onDelete;
  final VoidCallback? onReply;
  final Widget? quote;

  Future<void> confirmDeletion(BuildContext context) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Удалить у всех?'),
        content: Text(
          file != null
              ? 'Файл исчезнет из чата у всех участников.'
              : voiceSeconds != null
              ? 'Голосовое сообщение исчезнет у всех участников чата.'
              : roundSeconds != null
              ? 'Видеокружок исчезнет у всех участников чата.'
              : photoId == null
              ? 'Сообщение исчезнет у всех участников чата.'
              : 'Фото исчезнет из чата и сохранённых фото KitchenTable у всех участников.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Удалить у всех'),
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
          const SnackBar(
            content: Text('Не удалось удалить сообщение. Попробуйте ещё раз.'),
          ),
        );
      }
    }
  }

  final MessageStatus? status;
  final String author;
  final String text;
  final DateTime? time;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final at = time;
    final label = at == null
        ? author
        : '$author · ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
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
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: Padding(
                        // The frame contributes one pixel to the top inset.
                        padding: EdgeInsets.only(
                          top: isPhoto ? 5 : 4,
                          bottom: 5,
                        ),
                        child: Text(
                          label,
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
                    if (mine ? onDelete != null : onReply != null)
                      IconButton(
                        tooltip: mine ? 'Удалить сообщение' : 'Ответить',
                        onPressed: mine
                            ? () => confirmDeletion(context)
                            : onReply,
                        color: ink,
                        iconSize: mine ? 18 : 19,
                        padding: EdgeInsets.zero,
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        constraints: const BoxConstraints.tightFor(
                          width: 44,
                          height: 25,
                        ),
                        icon: Icon(mine ? Icons.more_vert : Icons.reply),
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
                  LinkTile(linkId!, mine: mine, ink: ink, key: ValueKey(linkId))
                else if (file != null && photoId != null)
                  DocumentTile(
                    photoId!,
                    file!,
                    mine: mine,
                    ink: ink,
                    sentAt: time,
                    key: ValueKey(photoId),
                  )
                else if (photoId != null)
                  PhotoTile(
                    photoId!,
                    mine: mine,
                    roundSeconds: roundSeconds,
                    voiceSeconds: voiceSeconds,
                    ink: ink,
                  )
                else
                  SelectionArea(
                    child: Text(text, style: TextStyle(color: ink)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
