import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'localization.dart';
import 'chat.dart';
import 'diagnostics.dart';
import 'avatars.dart';
import 'deferred.dart';
import 'offline.dart';
import 'client_platform.dart';
import 'firebase_transport.dart';
import 'chat_history_list.dart';
import 'contact_review_card.dart';
import 'conversation_header.dart';
import 'call_history.dart';
import 'device_services.dart';
import 'device_setup.dart';
import 'inbox.dart';
import 'interface_scale.dart';
import 'link_draft.dart';
import 'edit_composer.dart';
import 'message_edit.dart';
import 'message_reactions.dart';
import 'secure_messages.dart';
import 'message_bubble.dart';
import 'photo_widgets.dart';
import 'photo_transfer.dart';
import 'photo_storage.dart';
import 'outbox.dart';
import 'queued_bubble.dart';
import 'message_composer.dart';
import 'profiles.dart';
import 'room_transport.dart';
import 'appearance.dart';
import 'spectrum_theme.dart';
import 'unread.dart';
import 'video_calls.dart';
import 'winter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  diagnostics.start();
  final prefs = SharedPreferencesAsync();
  final credential = await installationKey(prefs);
  final setup = await prefs.getString(setupKey);
  final appearance = await readAppearance(prefs);
  final language = await readLanguage(prefs);
  await syncNativeLanguage(language);
  final profilePrefs = openProfilePreferences();
  final qrNames = <int, String>{};
  final names = await readProfileNames(profilePrefs, qrNames: qrNames);
  final unread = await loadUnread(prefs);
  final disk = PhotoStorage();
  final offline = await OfflineStore.open(disk, credential);
  runApp(
    ProviderScope(
      overrides: [
        offlineProvider.overrideWithValue(offline),
        photoStorageProvider.overrideWithValue(disk),
        outboxDiskProvider.overrideWith(
          (ref) => ref.watch(photoStorageProvider),
        ),
        unreadProvider.overrideWithValue(unread),
        credentialProvider.overrideWithValue(credential),
        themePreferencesProvider.overrideWithValue(prefs),
        initialAppearanceProvider.overrideWithValue(appearance),
        initialLanguageProvider.overrideWithValue(language),
        profilePreferencesProvider.overrideWithValue(profilePrefs),
        initialProfileNamesProvider.overrideWithValue(names),
        initialQrNamesProvider.overrideWithValue(qrNames),
      ],
      child: MyApp(home: startupHome(setup)),
    ),
  );
}

Widget? startupHome(String? setup, {bool? configured}) =>
    setup == null ||
        (isWindowsDesktop && !(configured ?? FirebaseDirect.configured))
    ? null
    : DeviceSetup(
        initial: setup,
        home: () => InboxPage(conversation: (peer) => ChatPage(peer: peer)),
      );

class MyApp extends ConsumerWidget {
  const MyApp({this.home, super.key});
  final Widget? home;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final current = appearance.current;
    final theme = current == null ? null : customTheme(current);
    return MaterialApp(
      builder: (context, child) =>
          InterfaceScale(factor: (current?.scale ?? 100) / 100, child: child!),
      theme: appearance.isLight ? theme ?? spectrumLight : spectrumLight,
      darkTheme: appearance.isLight ? spectrumBlack : theme ?? spectrumBlack,
      themeMode: appearance.isLight ? ThemeMode.light : ThemeMode.dark,
      title: 'KitchenTable',
      debugShowCheckedModeBanner: false,
      locale: ref.watch(languageProvider),
      localizationsDelegates: [
        AppStrings.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppStrings.supportedLocales,
      home: home ?? InboxPage(conversation: (peer) => ChatPage(peer: peer)),
    );
  }
}

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({required this.peer, super.key});
  final int peer;
  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  late final _draft = chatDraft(ref);
  int _limit = historyPageSize;
  bool _sending = false;
  String? _sendFailure;
  String? _replyTo;
  ComposerTarget? _edit;
  final _focus = FocusNode();

  late final UnreadLedger _unread;
  late final AppLifecycleListener _lifecycle;
  bool _currentRoute = false;
  final _listKey = GlobalKey();
  final _scroll = ScrollController();
  final _incoming = <int, (BuildContext, Message)>{};
  bool _readCheckScheduled = false;

  void _checkVisibleMessages() {
    if (_readCheckScheduled) return;
    _readCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readCheckScheduled = false;
      if (!mounted ||
          !_currentRoute ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      final viewport =
          _listKey.currentContext?.findRenderObject() as RenderBox?;
      if (viewport == null || !viewport.hasSize) return;
      final bounds = screenBounds(viewport);
      _incoming.removeWhere((_, item) => !item.$1.mounted);
      Message? latest;
      for (final (context, message) in _incoming.values) {
        final box = context.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) continue;
        if (bounds.overlaps(screenBounds(box)) &&
            (latest == null || latest.id < message.id)) {
          latest = message;
        }
      }
      if (latest != null) {
        final chat = ref.read(directChatProvider);
        if (chat.number != null && chat.connection != Connection.online) {
          ref
              .read(deferredProvider(chat.number!).notifier)
              .read(latest)
              .catchError((Object _) {});
        } else {
          ref.read(directChatProvider.notifier).markRead(latest);
        }
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _unread = ref.read(unreadProvider);
    _scroll.addListener(_checkVisibleMessages);
    _lifecycle = AppLifecycleListener(
      onStateChange: (_) => _updateVisibility(),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _currentRoute = ModalRoute.isCurrentOf(context) ?? false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateVisibility();
    });
  }

  void _updateVisibility() {
    if (_currentRoute &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _unread.showConversation(widget.peer);
      _checkVisibleMessages();
      WidgetsBinding.instance.ensureVisualUpdate();
    } else {
      _unread.hideConversation(widget.peer);
    }
  }

  @override
  void dispose() {
    _edit?.close();
    _lifecycle.dispose();
    _unread.hideConversation(widget.peer);
    _scroll.dispose();
    _draft.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _draft.text.trim();
    if (_sending || text.isEmpty) return;
    setState(() {
      _sending = true;
      _sendFailure = null;
    });
    try {
      await _draft.send(ref, peer: widget.peer, replyTo: _replyTo);
      if (!mounted) return;
      if (_draft.text.trim() == text) _draft.clear();
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _replyTo = null;
    } on Exception {
      if (mounted) {
        setState(() => _sendFailure = strings.couldNotSendTryAgain);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.peer;
    final names = ref.watch(displayNamesProvider);
    final peerName = names[peer] ?? context.strings.contactNumberLabel(peer);
    final chat = ref.watch(directChatProvider);
    final owner = chat.number;
    final changes = owner == null
        ? const <Json>[]
        : ref.watch(deferredProvider(owner));
    final messages = chat.messages
        .map(changes.applyDirect)
        .whereType<Message>();
    final sources = {
      for (final m in messages)
        if (m.review == null &&
            ((m.sender == peer && m.recipient == owner) ||
                (m.sender == owner && m.recipient == peer)))
          m.messageKey: m,
    };
    ReplyQuote quote(String id) {
      final m = sources[id];
      if (m == null) return const ReplyQuote();
      return ReplyQuote(
        author: m.sender == owner ? (names[null] ?? strings.you) : peerName,
        linkId: m.linkId,
        body:
            m.file?.name ??
            (m.voiceSeconds != null
                ? strings.voiceMessage
                : m.roundSeconds != null
                ? strings.videoMessage
                : m.photoId == null
                ? m.displayText
                : strings.photo),
      );
    }

    final progress = owner == null
        ? const ReceiptProgress()
        : ref.watch(messageReceiptsProvider(peer)).value ??
              const ReceiptProgress();
    final directions = [
      if (owner != null)
        for (final outgoing in [false, true])
          ref.watch(
            callHistoryProvider((owner: owner, peer: peer, outgoing: outgoing)),
          ),
    ];
    final entries =
        <ChatEntry>[
          ...messages.where(
            (row) => row.sender == peer || row.recipient == peer,
          ),
          if (owner != null)
            ...ref
                .watch(outboxProvider(owner))
                .where((job) => job.peer == peer),
          for (final history in directions) ...?history.value,
        ]..sort((a, b) {
          // A server timestamp can be later than the next local draft.
          if (a is QueuedMessage && b is! QueuedMessage) return 1;
          if (b is QueuedMessage && a is! QueuedMessage) return -1;
          final byTime = a.time.compareTo(b.time);
          if (byTime == 0 && a is Message && b is Message) {
            return a.id.compareTo(b.id);
          }
          return byTime;
        });
    final colors = Theme.of(context).colorScheme;
    final status = switch (chat.connection) {
      Connection.unconfigured => context.strings.theWebAppIsNotConnectedToThe,
      Connection.connecting || Connection.offline => context.strings.connecting,
      Connection.online => context.strings.online,
      Connection.banned => context.strings.theAdministratorBlockedYourAccess,
    };
    return Scaffold(
      appBar: ConversationHeader(
        avatar: AvatarId.user(peer),
        title: peerName,
        subtitle: status,
        icon: Icons.forum_outlined,
        actions: [
          IconButton(
            tooltip: context.strings.voiceCallDetail,
            icon: const Icon(Icons.call_outlined),
            onPressed: chat.connection == Connection.online
                ? () => ref.read(videoProvider).dial(peer, voice: true)
                : null,
          ),
          IconButton(
            tooltip: context.strings.videoCall,
            icon: const Icon(Icons.videocam_outlined),
            onPressed: chat.connection == Connection.online
                ? () => ref.read(videoProvider).dial(peer)
                : null,
          ),
        ],
      ),
      body: SeasonalBody(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: MessageComposer.maxWidth,
            ),
            child: Column(
              children: [
                Expanded(
                  child: entries.isEmpty
                      ? Center(
                          child: Text(
                            chat.connection == Connection.online
                                ? context.strings.noMessagesYet
                                : status,
                          ),
                        )
                      : ChatHistoryList(
                          key: _listKey,
                          controller: _scroll,
                          itemCount: entries.length.clamp(
                            0,
                            _limit + entries.whereType<QueuedMessage>().length,
                          ),
                          earlier:
                              entries.length >
                                  _limit +
                                      entries.whereType<QueuedMessage>().length
                              ? TextButton(
                                  onPressed: () =>
                                      setState(() => _limit += historyPageSize),
                                  child: Text(context.strings.earlierMessages),
                                )
                              : null,
                          timeAt: (i) => entries[entries.length - 1 - i].time,
                          itemBuilder: (context, index) {
                            final entry = entries[entries.length - 1 - index];
                            if (entry is CallEntry) {
                              return _CallBubble(call: entry);
                            }
                            if (entry is QueuedMessage) {
                              return QueuedBubble(
                                entry,
                                owner!,
                                names[null] ?? context.strings.you,
                                entry.reply == null
                                    ? null
                                    : quote(entry.reply!),
                                onEdit: _sending || _edit != null
                                    ? null
                                    : (target) => setState(() {
                                        _sendFailure = null;
                                        _edit = target;
                                      }),
                                key: ValueKey(entry.id),
                              );
                            }
                            final message = entry as Message;
                            if (message.review case final review?) {
                              if (owner != administratorNumber) {
                                return const SizedBox.shrink();
                              }
                              return ContactReviewCard(
                                key: ValueKey(review.id),
                                review: review,
                                decide: ref
                                    .read(directTransportProvider)
                                    .decideApproval,
                              );
                            }
                            final mine = message.sender == chat.number;
                            final vote = chat.removals.reactions[message.id];
                            final bubble = MessageBubble(
                              reactions:
                                  owner != null &&
                                      message.id > 0 &&
                                      (!mine || vote != null)
                                  ? MessageReactions(
                                      key: ValueKey(message.messageKey),
                                      id: message.messageKey,
                                      viewer: owner,
                                      mine: mine,
                                      votes: {message.recipient: ?vote},
                                    )
                                  : null,
                              status: mine
                                  ? changes.lookup(
                                              'edit',
                                              message.messageKey,
                                            ) !=
                                            null
                                        ? MessageStatus.sending
                                        : progress.status(message.id)
                                  : null,
                              photoId: message.photoId,
                              file: message.file,
                              linkId: message.linkId,
                              roundSeconds: message.roundSeconds,
                              voiceSeconds: message.voiceSeconds,
                              quote: message.replyTo == null
                                  ? null
                                  : quote(message.replyTo!),
                              edited: message.revision > 0,
                              onEdit:
                                  mine &&
                                      message.photoId == null &&
                                      message.id > 0 &&
                                      sources.containsKey(message.messageKey) &&
                                      _edit == null &&
                                      !_sending &&
                                      !(message.encrypted &&
                                          message.text == unreadableMessage)
                                  ? () => setState(() {
                                      _sendFailure = null;
                                      _edit = EditTarget.direct(message);
                                    })
                                  : null,
                              onReply:
                                  !mine &&
                                      !_sending &&
                                      _edit == null &&
                                      message.id > 0
                                  ? () {
                                      setState(
                                        () => _replyTo = message.messageKey,
                                      );
                                      _focus.requestFocus();
                                    }
                                  : null,
                              onDelete: mine && message.id > 0
                                  ? () => chat.connection == Connection.online
                                        ? ref
                                              .read(directChatProvider.notifier)
                                              .deleteMessage(
                                                message.id.toString(),
                                              )
                                        : ref
                                              .read(
                                                deferredProvider(owner!)
                                                    .notifier,
                                              )
                                              .delete(message.id.toString())
                                  : null,
                              text: message.text,
                              time: message.time,
                              mine: mine,
                              author: mine
                                  ? (names[null] ?? context.strings.you)
                                  : peerName,
                            );
                            if (mine) return bubble;
                            return Builder(
                              key: ValueKey(message.id),
                              builder: (context) {
                                _incoming[message.id] = (context, message);
                                _checkVisibleMessages();
                                return bubble;
                              },
                            );
                          },
                        ),
                ),
                const Divider(height: 1),
                if (directions.any((history) => history.hasError))
                  Text(context.strings.couldNotLoadCallHistory),
                if (_sendFailure case final failure?)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(failure, style: TextStyle(color: colors.error)),
                  ),
                if (_edit case final edit?)
                  EditComposer(edit, () {
                    edit.close();
                    setState(() => _edit = null);
                  })
                else
                  MessageComposer(
                    attachment: AttachPhoto(peer: peer),
                    controller: _draft,
                    focusNode: _focus,
                    reply: _replyTo == null ? null : quote(_replyTo!),
                    onCancelReply: _sending
                        ? null
                        : () => setState(() => _replyTo = null),
                    sending:
                        _sending ||
                        (_replyTo != null && !sources.containsKey(_replyTo)),
                    onSend: _send,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CallBubble extends StatelessWidget {
  const _CallBubble({required this.call});
  final CallEntry call;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(call.time),
      alwaysUse24HourFormat: true,
    );
    return Align(
      alignment: call.outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                call.outgoing ? Icons.north_east : Icons.south_west,
                size: 18,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(call.label),
                    Text(time, style: theme.textTheme.labelSmall),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
