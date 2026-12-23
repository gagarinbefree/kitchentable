import 'package:flutter/foundation.dart' show kReleaseMode, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'client_platform.dart';
import 'link_widgets.dart' show openSite;
import 'approval_status.dart';
import 'contact_invite.dart';
import 'profiles.dart';
import 'photo_widgets.dart';
import 'photo_transfer.dart';
import 'groups.dart';
import 'inbox_list.dart';
import 'group_pages.dart';
import 'settings.dart';
import 'unread.dart';
import 'video_calls.dart';
import 'video_page.dart';
import 'web_push_stub.dart' if (dart.library.js_interop) 'web_push.dart';
import 'update_page.dart' if (dart.library.js_interop) 'web_update_page.dart';

class InboxPage extends ConsumerStatefulWidget {
  const InboxPage({
    required this.conversation,
    this.checkUpdatesOnStart = kReleaseMode,
    super.key,
  });
  final bool checkUpdatesOnStart;
  final Widget Function(int peer) conversation;
  @override
  ConsumerState<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends ConsumerState<InboxPage> {
  late final AppLifecycleListener _lifecycle;
  late final VideoController _video;
  late final VoidCallback _stopCallListener;

  bool _visible(AppLifecycleState? state) =>
      state == AppLifecycleState.resumed ||
      (kIsWeb && state == AppLifecycleState.inactive);
  Route<void>? _callRoute;

  bool _ringing = false;

  Future<void> _androidVideo(String method, [bool? value]) async {
    if (!isAndroidDevice) return;
    try {
      await const MethodChannel('kitchentable/video')
          .invokeMethod<void>(method, value);
    } on PlatformException {
      // The visual invitation is also available with the ringer disabled.
    } on MissingPluginException {
      // Widget tests run without the Android ringer.
    }
  }

  void _showVideo() {
    if (!mounted) return;
    final call = _video.current;
    final ringing = call?.phase == VideoPhase.incoming;
    if (_ringing != ringing) {
      _ringing = ringing;
      _androidVideo(ringing ? 'start' : 'stop');
    }
    if (call != null && _callRoute == null) {
      _androidVideo('keepScreenOn', true);
      final name =
          ref.read(displayNamesProvider)[call.peer] ?? 'Абонент ${call.peer}';
      final navigator = Navigator.of(context);
      final route = MaterialPageRoute<void>(
        builder: (_) => VideoPage(controller: _video, call: call, name: name),
      );
      _callRoute = route;
      navigator.push(route).then((_) {
        if (_callRoute == route) {
          _callRoute = null;
          _androidVideo('keepScreenOn', false);
          if (_video.current == call) _video.hangUp();
        }
      });
    } else if (call == null && _callRoute != null) {
      _androidVideo('keepScreenOn', false);
      final route = _callRoute!;
      _callRoute = null;
      if (route.isActive) Navigator.of(context).removeRoute(route);
      if (_video.notice case final String message) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    if (!isWindowsDesktop && widget.checkUpdatesOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) offerUpdate(context, ref);
      });
    }
    _video = ref.read(videoProvider)
      ..foreground = _visible(WidgetsBinding.instance.lifecycleState)
      ..addListener(_showVideo);
    _stopCallListener = listenForWebCalls(_video.checkIncoming);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (kIsWeb && state != AppLifecycleState.detached) {
          final wasVisible = _video.foreground;
          _video.foreground = _visible(state);
          if (!wasVisible && _video.foreground) _video.checkIncoming();
          return;
        }
        if (state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) {
          _video.foreground = false;
          if (state == AppLifecycleState.detached ||
              _video.current?.canContinueInBackground != true) {
            _video.hangUp();
          }
        } else if (state == AppLifecycleState.resumed) {
          _video.foreground = true;
        }
      },
      onResume: () {
        ref.read(directChatProvider.notifier).refreshInbox();
        ref.read(photoSyncProvider)?.run();
        if (kIsWeb &&
            widget.checkUpdatesOnStart &&
            ModalRoute.isCurrentOf(context) == true) {
          offerUpdate(context, ref);
        }
      },
    );
  }

  @override
  void dispose() {
    if (_ringing) _androidVideo('stop');
    if (_callRoute != null) _androidVideo('keepScreenOn', false);
    _video.removeListener(_showVideo);
    _stopCallListener();
    _lifecycle.dispose();
    super.dispose();
  }

  void _open(int peer) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => widget.conversation(peer)));
  }

  void _edit(ProfileEditor editor) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => editor));
  }

  @override
  Widget build(BuildContext context) {
    final names = ref.watch(displayNamesProvider);
    ref.watch(photoSyncProvider);
    final inbox = ref.watch(directChatProvider);
    final approval = ref.watch(currentApprovalProvider).value;
    final unread = ref.watch(unreadProvider);
    final memberships = ref.watch(groupEntriesProvider);
    final groups = memberships.value ?? const <GroupEntry>[];
    final previews = <int, String>{};
    for (final message in inbox.messages) {
      final peer = message.sender == inbox.number
          ? message.recipient
          : message.sender;
      previews[peer] = message.text;
    }
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Абоненты',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Настройки',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsPage(),
                      ),
                    ),
                  ),
                  const SpectrumStripes(),
                  const SizedBox(width: 12),
                  PopupMenuButton<String>(
                    tooltip: 'Меню',
                    icon: const Icon(Icons.more_vert),
                    onSelected: (item) => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => item == 'photos'
                            ? const SavedPhotos()
                            : const CreateGroupPage(),
                      ),
                    ),
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'photos',
                        child: Text('Сохранённые фото'),
                      ),
                      PopupMenuItem(
                        value: 'group',
                        enabled: ref.read(groupStoreProvider) != null,
                        child: const Text('Создать группу'),
                      ),
                    ],
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          names[null] ?? 'Мой профиль',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (inbox.number != null)
                          SelectableText('Мой номер: ${inbox.number}'),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Мой профиль',
                    icon: const Icon(Icons.more_vert),
                    onPressed: () => _edit(
                      ProfileEditor(number: inbox.number, isMine: true),
                    ),
                  ),
                ],
              ),
              if (approval != null && approval.status != 'approved')
                ApprovalNotice(approval),
              Text(switch (inbox.connection) {
                Connection.unconfigured when isWindowsDesktop => 'Вход и переписка в этой сборке Windows пока недоступны. Можно настроить профиль и оформление.',
                Connection.unconfigured =>
                  'Веб-приложение ещё не подключено к серверу',
                Connection.connecting => 'Подключение…',
                Connection.online => 'На связи',
                Connection.offline => 'Соединение потеряно · повторяем',
              }, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 16),
              if (isWindowsDesktop &&
                  inbox.connection == Connection.unconfigured)
                FilledButton.icon(
                  onPressed: () => openSite(
                    context,
                    Uri.parse('https://gagarinbefree.github.io/kitchentable/'),
                  ),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Открыть веб-версию'),
                )
              else
                FilledButton(
                  onPressed: inbox.connection == Connection.online
                      ? () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const ContactInvitePage(),
                            ),
                          );
                        }
                      : null,
                  child: const Text('Добавить абонента'),
                ),
              const SizedBox(height: 12),
              const Divider(height: 1),
              if (memberships.hasError)
                TextButton(
                  onPressed: () => ref.invalidate(groupEntriesProvider),
                  child: const Text('Не удалось загрузить группы · Повторить'),
                ),
              Expanded(
                child: InboxList(
                  ids: [
                    for (final group in groups) 'group:${group.id}',
                    for (final peer in inbox.contacts) 'chat:$peer',
                  ],
                  itemBuilder: (_, index) {
                    if (index < groups.length) {
                      final group = groups[index];
                      return GroupTile(group, key: ValueKey(group.id));
                    }
                    final peer = inbox.contacts[index - groups.length];
                    final preview = previews[peer];
                    return ListTile(
                      contentPadding: const EdgeInsetsDirectional.only(
                        start: 16,
                      ),
                      leading: const Icon(Icons.person_outline),
                      title: Text(
                        names[peer] ?? 'Абонент $peer',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListenableBuilder(
                            listenable: unread,
                            builder: (context, _) {
                              final count = unread.countFor(peer);
                              return count == 0
                                  ? const SizedBox.shrink()
                                  : Semantics(
                                      label: 'Непрочитанных сообщений: $count',
                                      excludeSemantics: true,
                                      child: Badge.count(count: count),
                                    );
                            },
                          ),
                          IconButton(
                            tooltip: 'Редактировать имя абонента $peer',
                            icon: const Icon(Icons.more_vert),
                            onPressed: () => _edit(ProfileEditor(number: peer)),
                          ),
                        ],
                      ),
                      subtitle: preview == null
                          ? null
                          : Text(
                              preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onTap: () => _open(peer),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
