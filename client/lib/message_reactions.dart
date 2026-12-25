import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'chat.dart';

class MessageReactions extends ConsumerStatefulWidget {
  const MessageReactions({
    required this.id,
    required this.votes,
    required this.viewer,
    required this.mine,
    this.group,
    super.key,
  });

  final String id;
  final String? group;
  final Map<int, int> votes;
  final int viewer;
  final bool mine;

  @override
  ConsumerState<MessageReactions> createState() => _MessageReactionsState();
}

class _MessageReactionsState extends ConsumerState<MessageReactions> {
  int? pending;

  Future<void> change(int vote) async {
    if (pending != null || widget.mine) return;
    setState(() => pending = vote);
    try {
      await ref
          .read(directTransportProvider)
          .react(widget.id, vote, group: widget.group);
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось изменить реакцию. Повторите попытку.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appearance = ref.watch(appearanceProvider);
    final palette = appearance.current?.palette ?? SchemePalette.zxSpectrum;
    final colors = palette.reactionColors(light: appearance.isLight);
    final saved = widget.votes[widget.viewer] ?? 0;
    final current = pending ?? saved;
    final counts = <int, int>{
      for (final vote in [1, -1])
        vote:
            widget.votes.values.where((v) => v == vote).length -
            (saved == vote ? 1 : 0) +
            (current == vote ? 1 : 0),
    };
    return Wrap(
      spacing: 4,
      children: [
        for (final entry in counts.entries)
          if (!widget.mine || entry.value > 0)
            button(
              entry.key,
              entry.value,
              current == entry.key,
              entry.key == 1 ? colors.like : colors.dislike,
            ),
      ],
    );
  }

  Widget button(int vote, int count, bool selected, Color color) {
    final up = vote == 1;
    final title = up ? 'Нравится' : 'Не нравится';
    final label = !selected
        ? title
        : up
        ? 'Убрать лайк'
        : 'Убрать дизлайк';
    final filled = selected || widget.mine;
    final icon = up
        ? (filled ? Icons.thumb_up : Icons.thumb_up_outlined)
        : (filled ? Icons.thumb_down : Icons.thumb_down_outlined);
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Icon(icon, size: 19, color: color),
        if (count > 0)
          Text('$count', style: const TextStyle(color: Colors.white)),
      ],
    );
    if (widget.mine) {
      return Semantics(
        label: '$title, $count',
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: DecoratedBox(
            decoration: const ShapeDecoration(
              color: Colors.black87,
              shape: StadiumBorder(),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              child: content,
            ),
          ),
        ),
      );
    }
    return Semantics(
      selected: selected,
      child: TextButton(
        onPressed: pending == null ? () => change(selected ? 0 : vote) : null,
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 32),
          backgroundColor: Colors.black87,
          disabledBackgroundColor: Colors.black87,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: const StadiumBorder(),
        ),
        child: Tooltip(message: label, child: content),
      ),
    );
  }
}
