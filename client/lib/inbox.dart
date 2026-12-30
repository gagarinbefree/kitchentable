import 'package:flutter/foundation.dart' show kReleaseMode, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'chat.dart';
import 'call_history.dart';
import 'avatars.dart';
import 'deferred.dart';
import 'offline.dart';
import 'client_platform.dart';
import 'link_widgets.dart' show openSite;
import 'approval_status.dart';
import 'contact_invite.dart';
import 'profiles.dart';
import 'room_transport.dart' show administratorNumber, Message, MessageDisplay;
import 'photo_widgets.dart';
import 'photo_transfer.dart';
import 'groups.dart';
import 'hidden_chats.dart';
import 'inbox_list.dart';
import 'saved_notes.dart';
import 'saved_page.dart';
import 'outbox.dart';
import 'menu_label.dart';
import 'group_pages.dart';
import 'settings.dart';
import 'unread.dart';
import 'video_calls.dart';
import 'video_page.dart';
import 'windows_notifications.dart';
import 'winter.dart';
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
  WindowsInboxAlerts? _windows;
  Route<void>? _conversation;

  bool _visible(AppLifecycleState? state) =>
      isWindowsDesktop ||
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
      _windows?.ringing(ringing ? call : null);
      _androidVideo(ringing ? 'start' : 'stop');
    }
    if (call != null && _callRoute == null) {
      _androidVideo('keepScreenOn', true);
      final navigator = Navigator.of(context);
      final route = MaterialPageRoute<void>(
        builder: (_) => Consumer(
          builder: (_, ref, _) => VideoPage(
            controller: _video,
            avatar: Avatar(
              call.groupId != null
                  ? AvatarId.group(call.groupId!)
                  : AvatarId.user(call.peer),
              size: 40,
              fallback: const SizedBox.shrink(),
            ),
            call: call,
            names: ref.watch(displayNamesProvider),
            name:
                call.groupTitle ??
                ref.watch(displayNamesProvider)[call.peer] ??
                strings.contactNumberLabel(call.peer),
          ),
        ),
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
    if (isWindowsDesktop) {
      _windows = WindowsInboxAlerts(ref, _openNotification);
    }
    if (widget.checkUpdatesOnStart) {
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
        if (isWindowsDesktop && state != AppLifecycleState.detached) return;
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
        final owner = ref.read(directChatProvider).number;
        if (owner != null) ref.read(outboxProvider(owner).notifier).resume();
        if (ref.read(directChatProvider).connection == Connection.banned) {
          ref.read(directChatProvider.notifier).retryAccess();
          return;
        }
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
    _windows?.dispose();
    if (_ringing) _androidVideo('stop');
    if (_callRoute != null) _androidVideo('keepScreenOn', false);
    _video.removeListener(_showVideo);
    _stopCallListener();
    _lifecycle.dispose();
    super.dispose();
  }

  void _openNotification(String target) {
    if (!mounted || _video.current != null) return;
    if (ref.read(directChatProvider).connection == Connection.banned) return;
    if (target.startsWith('chat:')) {
      final peer = int.tryParse(target.substring(5));
      if (peer != null &&
          ref.read(directChatProvider).contacts.contains(peer)) {
        _open(peer);
      }
    } else if (target.startsWith('group:')) {
      final id = target.substring(6);
      final session = ref
          .read(groupEntriesProvider)
          .value
          ?.where((e) => e.id == id)
          .firstOrNull
          ?.session;
      if (session == null) return;
      final title = ref.read(groupDetailsProvider(id)).value?.title;
      if (title != null) _openGroup(session, title);
    }
  }

  void _open(int peer) =>
      _pushConversation('chat:$peer', (_) => widget.conversation(peer));

  void _openGroup(GroupSession session, String title) => _pushConversation(
    'group:${session.id}',
    (_) => groupConversation(session, title),
  );

  void _pushConversation(String target, WidgetBuilder builder) {
    if (_conversation?.isCurrent == true &&
        _conversation?.settings.name == target) {
      return;
    }
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(name: target),
      builder: builder,
    );
    _conversation = route;
    Navigator.of(context).push(route).then((_) {
      if (_conversation == route) _conversation = null;
    });
  }

  void _edit(ProfileEditor editor) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => editor));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(directChatProvider.select((s) => s.connection), (_, next) {
      if (next != Connection.banned) return;
      _video.hangUp();
      Navigator.of(context).popUntil((route) => route.isFirst);
    });
    ref.listen(deferredFailureProvider, (_, _) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.strings.couldNotApplyAPendingChangeCheckThe),
        ),
      );
    });
    final inbox = ref.watch(directChatProvider);
    if (inbox.connection == Connection.banned) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.block,
                    color: Theme.of(context).colorScheme.error,
                    size: 48,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    context.strings.theAdministratorBlockedYourAccess,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: ref
                        .read(directChatProvider.notifier)
                        .retryAccess,
                    icon: const Icon(Icons.refresh),
                    label: Text(context.strings.checkAccess),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final names = ref.watch(displayNamesProvider);
    final adminShield = Icon(
      Icons.admin_panel_settings_outlined,
      semanticLabel: context.strings.administrator,
      color: Theme.of(context).colorScheme.primary,
    );
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 300;
    final short = size.height < 300;
    ref.watch(photoSyncProvider);
    ref.watch(contactProfileSyncProvider);
    if (isAndroidDevice) ref.watch(androidContactNamesProvider);
    final approval = ref.watch(currentApprovalProvider).value;
    final unread = ref.watch(unreadProvider);
    final memberships = ref.watch(groupEntriesProvider);
    final allGroups = memberships.value ?? const <GroupEntry>[];
    final hidden = ref.watch(hiddenChatsProvider);
    final groups = [
      for (final group in allGroups)
        if (!hidden.containsKey('group:${group.id}')) group,
    ];
    final contacts = [
      for (final peer in inbox.contacts)
        if (!hidden.containsKey('chat:$peer')) peer,
    ];
    // Keep off-screen entries synchronized for the next offline launch.
    for (final peer in inbox.contacts) {
      ref.listen(avatarProvider(AvatarId.user(peer)), (_, _) {});
    }
    final changes = inbox.number == null
        ? const <Json>[]
        : ref.watch(deferredProvider(inbox.number!));
    final activity = <String, int>{};
    final previews = <int, String>{};
    final queuedGroups = <String, String>{};
    void directPreview(int peer, DateTime time, String text) {
      final key = 'chat:$peer';
      if ((activity[key] ?? -1) > time.microsecondsSinceEpoch) return;
      activity[key] = time.microsecondsSinceEpoch;
      previews[peer] = text;
    }

    // Keep the first page even for groups below the visible part of the list.
    for (final entry in allGroups) {
      ref.watch(groupDetailsProvider(entry.id));
      if (entry.session case final session?) {
        ref.listen(avatarProvider(AvatarId.group(entry.id)), (_, _) {});
        final post = latestGroupPost(ref, session, changes);
        final at = post?.sentAt;
        if (at != null) {
          activity['group:${entry.id}'] = at.microsecondsSinceEpoch;
        }
      }
    }
    for (final message
        in inbox.messages.map(changes.applyDirect).whereType<Message>()) {
      final peer = message.sender == inbox.number
          ? message.recipient
          : message.sender;
      directPreview(peer, message.time, message.displayText);
    }
    String? savedPreview;
    if (inbox.number case final owner?) {
      final last = ref
          .watch(savedNotesProvider(recentNotes(owner)))
          .firstOrNull;
      if (last != null) {
        activity['saved'] = last['time'];
        savedPreview = last['fileName'] ?? last['text'];
      }
      for (final call in ref.watch(lastCallsProvider(owner)).entries) {
        directPreview(call.key, call.value.time, call.value.label);
      }
      for (final job in ref.watch(outboxProvider(owner))) {
        if (job.sent || job.failure != null) continue;
        final label = switch (job) {
          QueuedMessage(:final body) when body.isNotEmpty => body,
          QueuedMessage(file: final file?) => file.name,
          QueuedMessage(voice: != null) => context.strings.voiceMessage,
          QueuedMessage(round: != null) => context.strings.videoMessage,
          QueuedMessage(link: true) => context.strings.labelLinkDetail,
          _ => context.strings.photo,
        };
        if (job.peer == owner && job.media) {
          if ((activity['saved'] ?? -1) <= job.time.microsecondsSinceEpoch) {
            activity['saved'] = job.time.microsecondsSinceEpoch;
            savedPreview = label;
          }
        } else if (job.peer case final peer?) {
          directPreview(peer, job.time, label);
        } else if (job.group case final group?) {
          final key = 'group:$group';
          if ((activity[key] ?? -1) > job.time.microsecondsSinceEpoch) continue;
          activity[key] = job.time.microsecondsSinceEpoch;
          queuedGroups[group] = label;
        }
      }
    }
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: SeasonalBody(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: narrow ? 6 : 16,
            vertical: short ? 0 : (narrow ? 6 : 16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        context.strings.contacts,
                        maxLines: 1,
                        style: narrow
                            ? Theme.of(context).textTheme.titleMedium
                            : Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: context.strings.settings,
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsPage(),
                      ),
                    ),
                  ),
                  if (!narrow)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14),
                      child: SpectrumStripes(),
                    ),
                  ExcludeFocus(
                    excluding: isWindowsDesktop,
                    child: PopupMenuButton<Widget>(
                      tooltip: context.strings.menu,
                      icon: const Icon(Icons.more_vert),
                      onSelected: (page) => Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => page)),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: SavedPhotos(),
                          child: MenuLabel(
                            Icons.photo_library_outlined,
                            context.strings.savedPhotos,
                          ),
                        ),
                        PopupMenuItem(
                          value: const ContactInvitePage(),
                          enabled: inbox.connection == Connection.online,
                          child: MenuLabel(
                            Icons.person_add_outlined,
                            context.strings.addContact,
                          ),
                        ),
                        PopupMenuItem(
                          value: const CreateGroupPage(),
                          enabled: ref.read(groupStoreProvider) != null,
                          child: MenuLabel(
                            Icons.group_add_outlined,
                            context.strings.createGroup,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  if (inbox.number case final own?)
                    Padding(
                      padding: const EdgeInsets.only(right: InboxAvatar.gap),
                      child: InboxAvatar(
                        AvatarId.user(own),
                        fallback: own == administratorNumber
                            ? adminShield
                            : const SizedBox.shrink(),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          names[null] ?? context.strings.myProfile,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (inbox.number != null && names[null] == null)
                          SelectableText(
                            context.strings.myNumber(inbox.number!),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: context.strings.myProfile,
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
                Connection.unconfigured when isWindowsDesktop =>
                  context.strings.firebaseIsNotConfiguredForThisWindowsBuild,
                Connection.unconfigured =>
                  context.strings.theWebAppIsNotConnectedToThe,
                Connection.connecting ||
                Connection.offline => context.strings.connecting,
                Connection.online => context.strings.online,
                Connection.banned =>
                  context.strings.theAdministratorBlockedYourAccess,
              }, style: Theme.of(context).textTheme.bodySmall),
              if (isWindowsDesktop &&
                  inbox.connection == Connection.unconfigured) ...[
                if (!short) const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => openSite(
                    context,
                    Uri.parse('https://gagarinbefree.github.io/kitchentable/'),
                  ),
                  icon: const Icon(Icons.open_in_new),
                  label: Text(context.strings.openWebApp),
                ),
              ],
              if (!short) const SizedBox(height: 12),
              const Divider(height: 1),
              if (memberships.hasError)
                TextButton(
                  onPressed: () => ref.invalidate(groupEntriesProvider),
                  child: Text(context.strings.couldNotLoadGroupsRetry),
                ),
              Expanded(
                child: InboxList(
                  activity: activity,
                  ids: [
                    for (final group in groups) 'group:${group.id}',
                    for (final peer in contacts) 'chat:$peer',
                    if (inbox.number != null && !hidden.containsKey('saved'))
                      'saved',
                  ],
                  itemBuilder: (_, index) {
                    if (index < groups.length) {
                      final group = groups[index];
                      return GroupTile(
                        group,
                        queuedPreview: queuedGroups[group.id],
                        onOpen: _openGroup,
                        key: ValueKey(group.id),
                      );
                    }
                    if (index == groups.length + contacts.length) {
                      return SavedTile(inbox.number!, savedPreview);
                    }
                    final peer = contacts[index - groups.length];
                    final admin = peer == administratorNumber;
                    final preview = previews[peer];
                    return ListTile(
                      leading: InboxAvatar(
                        AvatarId.user(peer),
                        fallback: admin
                            ? adminShield
                            : const Icon(Icons.person_outline),
                      ),
                      title: InboxTitle(
                        'chat:$peer',
                        Text(
                          names[peer] ??
                              context.strings.contactNumberLabel(peer),
                          style: admin
                              ? const TextStyle(fontWeight: FontWeight.bold)
                              : null,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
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
                                      label: context.strings.unreadMessages(
                                        count,
                                      ),
                                      excludeSemantics: true,
                                      child: Badge.count(count: count),
                                    );
                            },
                          ),
                          InboxMenu(
                            'chat:$peer',
                            tooltip: admin
                                ? context.strings.administratorProfile
                                : context.strings.editContactName(
                                    (names[peer] ?? peer).toString(),
                                  ),
                            onProfile: () => _edit(ProfileEditor(number: peer)),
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
