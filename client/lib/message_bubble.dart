import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'spectrum_theme.dart';
import 'room_transport.dart';
import 'photo_widgets.dart';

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

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.text,
    required this.time,
    required this.mine,
    required this.author,
    required this.status,
    this.photoId,
    this.onDelete,
  });
  final String? photoId;
  final Future<void> Function()? onDelete;

  Future<void> confirmDeletion(BuildContext context) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Удалить у всех?'),
        content: Text(
          photoId == null ? 'Сообщение исчезнет у всех участников чата.' : 'Фото исчезнет из чата и сохранённых фото KitchenTable у всех участников.',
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
    final isPhoto = photoId != null;
    final incoming = Theme.of(context).extension<IncomingBubbleTheme>()?.fill;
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
                : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        style: Theme.of(context).textTheme.labelSmall
                            ?.copyWith(color: ink),
                      ),
                    ),
                    if (status != null) ...[
                      const SizedBox(width: 4),
                      _StatusIcon(status: status!, ink: ink),
                    ],
                    if (mine && onDelete != null)
                      IconButton(
                        tooltip: 'Удалить сообщение',
                        onPressed: () => confirmDeletion(context),
                        color: ink,
                        iconSize: 18,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        icon: const Icon(Icons.more_vert),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                if (photoId != null)
                  PhotoTile(photoId!, mine: mine)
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
