import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications_windows/flutter_local_notifications_windows.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'localization.dart';
import 'chat.dart';
import 'groups.dart';
import 'offline.dart' show historyPageSize;
import 'profiles.dart';
import 'room_transport.dart' show MessageDisplay;
import 'unread.dart';
import 'video_calls.dart';

abstract interface class WindowsToasts {
  void start(void Function(String) activate);
  void show(String target, String title, String body);
  void cancel(String target);
}

final windowsToastsProvider = Provider<WindowsToasts>((ref) {
  final sink = _SystemToasts();
  ref.onDispose(sink.plugin.dispose);
  return sink;
});

class _SystemToasts implements WindowsToasts {
  final plugin = FlutterLocalNotificationsWindows();
  static const tray = MethodChannel('kitchentable/tray');
  late final Future<bool> ready;

  @override
  void start(void Function(String) activate) {
    ready = plugin
        .initialize(
          settings: const WindowsInitializationSettings(
            appName: 'KitchenTable',
            appUserModelId: 'GagarinBeFree.KitchenTable',
            guid: 'af2fe90a-7250-4950-bf49-a3013543d1fd',
            groupName: 'KitchenTable',
          ),
          onDidReceiveNotificationResponse: (event) async {
            await tray.invokeMethod<void>('restore');
            activate(event.payload ?? '');
          },
        )
        .catchError((Object error) {
          debugPrint('Windows notifications unavailable: ${error.runtimeType}');
          return false;
        });
  }

  // Reuse a single notification per conversation. No message text in the
  // activation payload, and no control characters in the XML text nodes.
  int _id(String target) =>
      target == 'call' ? 0 : (target.hashCode & 0x3fffffff) + 1;
  String _text(String text) {
    final clean = text.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim();
    return clean.characters.length > 500
        ? '${clean.characters.take(500)}…'
        : clean;
  }

  Future<void> _send(Future<void> Function() action) async {
    try {
      if (await ready) await action();
    } catch (error) {
      debugPrint('Windows notification failed: ${error.runtimeType}');
    }
  }

  @override
  void show(String target, String title, String body) {
    unawaited(
      _send(
        () => plugin.show(
          id: _id(target),
          title: _text(title),
          body: _text(body),
          payload: target,
          notificationDetails: target == 'call'
              ? const WindowsNotificationDetails(
                  scenario: WindowsNotificationScenario.incomingCall,
                )
              : null,
        ),
      ),
    );
  }

  @override
  void cancel(String target) =>
      unawaited(_send(() => plugin.cancel(id: _id(target))));
}

// Keep listening while Flutter is not rendering frames in the tray. The same
// latest-post providers are shared with the inbox, including off-screen groups.
class WindowsInboxAlerts {
  WindowsInboxAlerts(this.ref, void Function(String) activate) {
    toasts.start(activate);
    cursor = unread.syncedCursor;
    unread.addListener(_messages);
    ref.listenManual(groupEntriesProvider, (_, next) {
      final entries = next.value;
      if (entries == null) return;
      final sessions = {for (final entry in entries) ?entry.session};
      for (final session in groups.keys.toList()) {
        if (!sessions.contains(session)) {
          groups.remove(session)!();
          latest.remove(session);
          toasts.cancel('group:${session.id}');
        }
      }
      for (final entry in entries) {
        final session = entry.session;
        if (session == null) continue;
        final post = latest[session];
        if (post != null && entry.hasRead(post)) {
          toasts.cancel('group:${entry.id}');
        }
        groups.putIfAbsent(session, () => _listen(session));
      }
    }, fireImmediately: true);
  }

  final WidgetRef ref;
  late final toasts = ref.read(windowsToastsProvider);
  late final unread = ref.read(unreadProvider);
  int? cursor;
  final alerted = <int>{};
  final groups = <GroupSession, VoidCallback>{};
  final latest = <GroupSession, GroupPost?>{};
  bool get background =>
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  void _messages() {
    final after = cursor;
    cursor = unread.syncedCursor;
    alerted.removeWhere((peer) {
      if (unread.countFor(peer) != 0) return false;
      toasts.cancel('chat:$peer');
      return true;
    });
    if (after == null || cursor == after || !background) return;
    final inbox = ref.read(directChatProvider);
    final names = ref.read(displayNamesProvider);
    final seen = <int>{};
    for (final message in inbox.messages.reversed) {
      if (message.id <= after) break;
      final peer = message.sender;
      if (message.recipient != inbox.number ||
          unread.countFor(peer) == 0 ||
          !seen.add(peer)) {
        continue;
      }
      alerted.add(peer);
      toasts.show(
        'chat:$peer',
        names[peer] ?? strings.contactNumberLabel(peer),
        message.displayText,
      );
    }
  }

  VoidCallback _listen(GroupSession session) {
    final details = ref.listenManual(
      groupDetailsProvider(session.id),
      (_, _) {},
    );
    final posts = ref.listenManual(
      // A minimized window may have no frames to rebuild a derived provider.
      // Listen directly to the shared page's Firestore stream.
      groupHistoryProvider((session: session, limit: historyPageSize)),
      (_, snapshot) {
        final value = snapshot.value;
        if (value == null) return;
        final post = value.firstOrNull;
        final first = !latest.containsKey(session);
        final previous = latest[session];
        if (post == null) {
          latest.putIfAbsent(session, () => null);
          return;
        }
        final at = post.sentAt;
        if (at == null) return;
        if (previous != null) {
          final order = at.compareTo(previous.sentAt!);
          if (order < 0 ||
              (order == 0 && post.id.compareTo(previous.id) <= 0)) {
            return;
          }
        }
        latest[session] = post;
        final owner = ref.read(directChatProvider).number;
        if (first ||
            owner == null ||
            !background ||
            post.joined ||
            !post.incomingFor(session.id, owner)) {
          return;
        }
        final entry = ref
            .read(groupEntriesProvider)
            .value
            ?.where((e) => e.session == session)
            .firstOrNull;
        if (entry == null || entry.hasRead(post)) return;
        final title = groupLabel(
          session.id,
          details.read().value?.title ?? strings.group,
        );
        final author =
            ref.read(displayNamesProvider)[post.sender] ?? post.displayAuthor;
        toasts.show(
          'group:${session.id}',
          '$title · $author',
          post.displayBody,
        );
      },
      fireImmediately: true,
    );
    return () {
      posts.close();
      details.close();
    };
  }

  void ringing(VideoSession? call) {
    if (call == null) {
      toasts.cancel('call');
    } else if (background) {
      final name =
          call.groupTitle ??
          ref.read(displayNamesProvider)[call.peer] ??
          strings.contactNumberLabel(call.peer);
      toasts.show(
        'call',
        name,
        call.groupTitle != null
            ? strings.incomingGroupVideo
            : call.voice
            ? strings.incomingVoiceCall
            : strings.incomingVideoCall,
      );
    }
  }

  void dispose() {
    unread.removeListener(_messages);
    // WidgetRef closes the manual Riverpod listeners on unmount.
  }
}
