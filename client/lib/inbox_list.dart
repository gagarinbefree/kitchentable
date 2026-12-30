import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'avatars.dart';
import 'inbox_pins.dart';
import 'menu_label.dart';
import 'room_transport.dart' show PinChange;

class InboxAvatar extends StatelessWidget {
  const InboxAvatar(this.id, {required this.fallback, super.key});

  static const gap = 8.0;
  final AvatarId? id;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final target = id;
    return SizedBox.square(
      dimension: 36,
      child: Center(
        child: target == null ? fallback : Avatar(target, fallback: fallback),
      ),
    );
  }
}

class InboxTitle extends ConsumerWidget {
  const InboxTitle(this.id, this.title, {super.key});
  final String id;
  final Widget title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(inboxPinsProvider.select((pins) => pins.contains(id)))) {
      return title;
    }
    return Row(
      spacing: 6,
      children: [
        Flexible(child: title),
        Icon(
          Icons.push_pin,
          size: 16,
          semanticLabel: context.strings.pinned,
          color: Theme.of(context).colorScheme.primary,
        ),
      ],
    );
  }
}

class InboxMenu extends ConsumerWidget {
  const InboxMenu(this.id, {required this.tooltip, this.onProfile, super.key});
  final String id;
  final String tooltip;
  final VoidCallback? onProfile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pinned = ref.watch(
      inboxPinsProvider.select((pins) => pins.contains(id)),
    );
    return PopupMenuButton<String>(
      tooltip: tooltip,
      icon: const Icon(Icons.more_vert),
      onSelected: (action) {
        if (action == 'profile') {
          onProfile?.call();
        } else {
          savePin(context, ref, PinChange(id, !pinned));
        }
      },
      itemBuilder: (context) => [
        if (onProfile != null)
          PopupMenuItem(
            value: 'profile',
            child: id == 'saved'
                ? MenuLabel(
                    Icons.bookmark_outline,
                    context.strings.chatSettings,
                  )
                : id.startsWith('group:')
                ? MenuLabel(Icons.groups_outlined, context.strings.groupMembers)
                : MenuLabel(
                    Icons.person_outline,
                    context.strings.contactProfile,
                  ),
          ),
        PopupMenuItem(
          value: 'pin',
          child: pinned
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 12,
                  children: [
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        const Icon(Icons.push_pin_outlined, size: 20),
                        Transform.rotate(
                          angle: 0.7854,
                          child: Container(
                            width: 22,
                            height: 2,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                    Flexible(child: Text(context.strings.unpin)),
                  ],
                )
              : MenuLabel(Icons.push_pin_outlined, context.strings.pin),
        ),
      ],
    );
  }
}

class InboxList extends ConsumerWidget {
  const InboxList({
    required this.ids,
    required this.itemBuilder,
    this.activity = const {},
    super.key,
  });

  final List<String> ids;
  final IndexedWidgetBuilder itemBuilder;
  final Map<String, int> activity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ids.isEmpty) {
      return Center(child: Text(context.strings.noContactsYet));
    }
    final pins = ref.watch(inboxPinsProvider);
    final indices = {for (final (i, id) in ids.indexed) id: i};
    final visible = inboxOrder(ids, pins, activity);
    final count = pins.where(indices.containsKey).length;
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      itemCount: visible.length,
      onReorderItem: (from, to) {
        if (from >= count) return;
        final target = to.clamp(0, count - 1);
        if (from == target) return;
        final pinned = visible.take(count).toList();
        final id = pinned.removeAt(from);
        savePin(
          context,
          ref,
          PinChange(
            id,
            true,
            before: target < pinned.length ? pinned[target] : null,
          ),
        );
      },
      itemBuilder: (context, index) {
        final id = visible[index];
        return Listener(
          key: ValueKey(id),
          onPointerDown: (event) {
            if (index >= count ||
                count < 2 ||
                event.buttons != kPrimaryButton) {
              return;
            }
            // Choose per pointer so Windows touchscreens can still scroll.
            final MultiDragGestureRecognizer recognizer =
                event.kind == PointerDeviceKind.mouse
                ? ImmediateMultiDragGestureRecognizer()
                : DelayedMultiDragGestureRecognizer();
            SliverReorderableList.of(context).startItemDragReorder(
              index: index,
              event: event,
              recognizer: recognizer
                ..gestureSettings = MediaQuery.gestureSettingsOf(context),
            );
          },
          child: ListTileTheme.merge(
            contentPadding: EdgeInsets.zero,
            minLeadingWidth: 0,
            horizontalTitleGap: InboxAvatar.gap,
            // Desktop density must not move titles relative to the profile row.
            visualDensity: VisualDensity(
              vertical: Theme.of(context).visualDensity.vertical,
            ),
            child: itemBuilder(context, indices[id]!),
          ),
        );
      },
    );
  }
}
