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
  });
  final String? photoId;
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
