import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'avatars.dart';
import 'profiles.dart';

const _key = 'inbox.order';
final initialInboxOrderProvider = Provider((ref) => const <String>[]);

Future<List<String>> readInboxOrder(SharedPreferencesAsync prefs) async {
  final saved = await prefs.getString(_key);
  if (saved != null) {
    try {
      final ids = jsonDecode(saved);
      if (ids is List) return ids.whereType<String>().toSet().toList();
    } on FormatException {
      // An unreadable preference should not prevent opening the inbox.
    }
  }
  return const [];
}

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

class InboxList extends ConsumerStatefulWidget {
  const InboxList({required this.ids, required this.itemBuilder, super.key});

  final List<String> ids;
  final IndexedWidgetBuilder itemBuilder;

  @override
  ConsumerState<InboxList> createState() => _InboxListState();
}

class _InboxListState extends ConsumerState<InboxList> {
  late List<String> _order = ref.read(initialInboxOrderProvider);
  Future<void> _pending = Future.value();

  void _move(List<String> visible, int from, int to) {
    final next = List.of(visible);
    next.insert(to, next.removeAt(from));
    setState(() => _order = next);
    final prefs = ref.read(profilePreferencesProvider);
    _pending = _pending
        .then((_) => prefs.setString(_key, jsonEncode(next)))
        .catchError((Object _) {
          if (mounted && _order == next) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Не удалось сохранить порядок чатов'),
              ),
            );
          }
        });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.ids.isEmpty) {
      return const Center(child: Text('Пока нет абонентов'));
    }
    final indices = {for (final (i, id) in widget.ids.indexed) id: i};
    // Groups and contacts arrive independently. Never persist a partial
    // snapshot just because one of the streams has not loaded yet.
    final visible = {
      ..._order.where(indices.containsKey),
      ...widget.ids,
    }.toList();
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      itemCount: visible.length,
      onReorderItem: (from, to) => _move(visible, from, to),
      itemBuilder: (context, index) {
        final id = visible[index];
        return Listener(
          key: ValueKey(id),
          onPointerDown: (event) {
            if (visible.length < 2 || event.buttons != kPrimaryButton) return;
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
            child: widget.itemBuilder(context, indices[id]!),
          ),
        );
      },
    );
  }
}
