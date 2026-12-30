import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'appearance.dart';
import 'chat.dart';
import 'deferred.dart';
import 'profiles.dart';
import 'offline.dart';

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
      if (ref.read(offlineProvider) != null &&
          ref.read(directChatProvider).connection != Connection.online) {
        await ref
            .read(deferredProvider(widget.viewer).notifier)
            .react(widget.id, vote, group: widget.group);
        return;
      }
      await ref
          .read(directTransportProvider)
          .react(widget.id, vote, group: widget.group);
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.couldNotChangeYourReactionTryAgain)),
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
    final local = ref.watch(offlineProvider) == null
        ? null
        : ref
              .watch(deferredProvider(widget.viewer))
              .lookup('vote', widget.id, widget.group);
    final current =
        pending ?? local?['vote'] as int? ?? widget.votes[widget.viewer] ?? 0;
    final people = <int, List<int>>{1: [], -1: []};
    people[current]?.add(widget.viewer);
    for (final entry in widget.votes.entries) {
      if (entry.key != widget.viewer) people[entry.value]?.add(entry.key);
    }
    return Wrap(
      spacing: 4,
      children: [
        for (final entry in people.entries)
          if (!widget.mine || entry.value.isNotEmpty)
            button(
              vote: entry.key,
              voters: entry.value,
              selected: current == entry.key,
              color: entry.key == 1 ? colors.like : colors.dislike,
            ),
      ],
    );
  }

  Widget button({
    required int vote,
    required List<int> voters,
    required bool selected,
    required Color color,
  }) {
    final count = voters.length;
    final key = ValueKey(vote);
    final up = vote == 1;
    final title = up ? strings.like : strings.dislike;
    final label = !selected
        ? title
        : up
        ? strings.removeLike
        : strings.removeDislike;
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
          Text(
            '$count',
            style: TextStyle(color: DefaultTextStyle.of(context).style.color),
          ),
      ],
    );
    final list = _ReactionPeople(
      title: up ? strings.likes : strings.dislikes,
      voters: voters,
      viewer: widget.viewer,
    );
    void showPeople() {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: false,
        builder: (_) => SafeArea(top: false, child: list),
      );
    }

    final control = widget.mine
        ? Semantics(
            label: '$title, $count',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: showPeople,
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(9, 8, 9, 4),
                  child: content,
                ),
              ),
            ),
          )
        : Semantics(
            selected: selected,
            child: TextButton(
              onPressed: pending == null
                  ? () => change(selected ? 0 : vote)
                  : null,
              onLongPress: count == 0 ? null : showPeople,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: content,
            ),
          );
    if (count == 0) return Tooltip(key: key, message: label, child: control);
    return RawTooltip(
      key: key,
      semanticsTooltip: widget.mine
          ? (up ? strings.likedBy : strings.dislikedBy)
          : label,
      // Touch opens the sheet. Mouse hover keeps the list open over the panel.
      triggerMode: TooltipTriggerMode.manual,
      hoverDelay: const Duration(milliseconds: 220),
      dismissDelay: const Duration(milliseconds: 200),
      positionDelegate: (info) => positionDependentBox(
        size: info.overlaySize,
        childSize: info.tooltipSize,
        target: info.target,
        preferBelow: true,
        verticalOffset: info.targetSize.height / 2 + 2,
      ),
      tooltipBuilder: (context, animation) => FadeTransition(
        opacity: animation,
        child: Material(
          elevation: 6,
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 210,
              maxHeight: MediaQuery.sizeOf(context).height * .42,
            ),
            child: list,
          ),
        ),
      ),
      child: control,
    );
  }
}

class _ReactionPeople extends ConsumerWidget {
  const _ReactionPeople({
    required this.title,
    required this.voters,
    required this.viewer,
  });

  final String title;
  final List<int> voters;
  final int viewer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final names = ref.watch(displayNamesProvider);
    final theme = Theme.of(context);
    return ListView.builder(
      primary: false,
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      itemCount: voters.length + 1,
      itemBuilder: (_, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(
              '$title · ${voters.length}',
              style: theme.textTheme.titleSmall,
            ),
          );
        }
        final number = voters[index - 1];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Text(
            number == viewer
                ? context.strings.you
                : names[number] ?? context.strings.contactNumberLabel(number),
            style: theme.textTheme.bodyMedium,
          ),
        );
      },
    );
  }
}
