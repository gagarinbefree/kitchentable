import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'chat.dart';
import 'deferred.dart';
import 'offline.dart';
import 'room_transport.dart';

final _remotePins = StreamProvider.autoDispose.family<List<String>, int>((
  ref,
  owner,
) {
  final online = ref.watch(
    directChatProvider.select((s) => s.connection == Connection.online),
  );
  if (!online) return const Stream.empty();
  final cache = ref.watch(offlineProvider);
  return ref.watch(directTransportProvider).watchPins(owner).map((pins) {
    cache?.remember(owner, 'pins', pins);
    return pins;
  });
});

final inboxPinsProvider = Provider.autoDispose<List<String>>((ref) {
  final owner = ref.watch(directChatProvider.select((s) => s.number));
  if (owner == null) return const [];
  final cache = ref.watch(offlineProvider);
  final cached = cache?.initial?.number == owner
      ? cache?.extra['pins'] as List?
      : null;
  var order =
      ref.watch(_remotePins(owner)).value ??
      cached?.cast<String>() ??
      const <String>[];
  for (final action in ref.watch(deferredProvider(owner))) {
    if (action['kind'] == 'pin') order = queuedPin(action).apply(order);
  }
  return order;
});

Future<void> savePin(
  BuildContext context,
  WidgetRef ref,
  PinChange change,
) async {
  final owner = ref.read(directChatProvider).number;
  if (owner == null) return;
  try {
    await ref.read(deferredProvider(owner).notifier).pin(change);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(strings.couldNotSaveChatOrder)));
  }
}

// Missing rows (e.g. groups still loading) keep their place in the saved pins.
// Break ties by the original directory order, including for empty chats.
List<String> inboxOrder(
  List<String> ids,
  List<String> pins,
  Map<String, int> activity,
) {
  final index = {for (final (i, id) in ids.indexed) id: i};
  final first = pins.where(index.containsKey).toSet();
  final rest = ids.where((id) => !first.contains(id)).toList();
  rest.sort((a, b) {
    final time = (activity[b] ?? -1).compareTo(activity[a] ?? -1);
    return time != 0 ? time : index[a]!.compareTo(index[b]!);
  });
  return [...first, ...rest];
}
