import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'chat.dart';
import 'call_history.dart';
import 'inbox.dart';
import 'profiles.dart';
import 'room_transport.dart';
import 'settings.dart';
import 'unread.dart';
import 'video_calls.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = SharedPreferencesAsync();
  var credential = await prefs.getString('direct.deviceKey');
  if (credential == null) {
    final random = Random.secure();
    credential = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await prefs.setString('direct.deviceKey', credential);
  }
  final mode = await readThemeMode(prefs);
  final profilePrefs = openProfilePreferences();
  final names = await readProfileNames(profilePrefs);
  final unread = await loadAndroidUnread();
  runApp(
    ProviderScope(
      overrides: [
        unreadProvider.overrideWithValue(unread),
        credentialProvider.overrideWithValue(credential),
        themePreferencesProvider.overrideWithValue(prefs),
        initialThemeModeProvider.overrideWithValue(mode),
        profilePreferencesProvider.overrideWithValue(profilePrefs),
        initialProfileNamesProvider.overrideWithValue(names),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends ConsumerWidget {
  const MyApp({this.home, super.key});
  final Widget? home;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      theme: spectrumLight,
      darkTheme: spectrumBlack,
      themeMode: ref.watch(themeModeProvider),
      title: 'KitchenTable',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: {
        const Locale('en'),
        ...kMaterialSupportedLanguages.map(Locale.new),
      },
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
  final _draft = TextEditingController();
  bool _sending = false;
  bool _sendFailed = false;
  String? _token;
  String? _lastText;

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
      final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
      _incoming.removeWhere((_, item) => !item.$1.mounted);
      Message? latest;
      for (final (context, message) in _incoming.values) {
        final box = context.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) continue;
        if (bounds.overlaps(box.localToGlobal(Offset.zero) & box.size) &&
            (latest == null || latest.id < message.id)) {
          latest = message;
        }
      }
      if (latest != null) {
        ref.read(directChatProvider.notifier).markRead(latest);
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
    _lifecycle.dispose();
    _unread.hideConversation(widget.peer);
    _scroll.dispose();
    _draft.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _draft.text.trim();
    if (_sending || text.isEmpty) return;
    if (_lastText != text) _token = const Uuid().v4();
    _lastText = text;
    setState(() {
      _sending = true;
      _sendFailed = false;
    });
    try {
      await ref
          .read(directChatProvider.notifier)
          .sendTo(widget.peer, text, _token!);
      if (!mounted) return;
      if (_draft.text.trim() == text) _draft.clear();
      _lastText = null;
    } on Exception {
      if (mounted) setState(() => _sendFailed = true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.peer;
    final names = ref.watch(profileNamesProvider);
    final peerName = names[peer] ?? 'Абонент $peer';
    final chat = ref.watch(directChatProvider);
    final owner = chat.number;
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
          ...chat.messages.where(
            (row) => row.sender == peer || row.recipient == peer,
          ),
          ...chat.outbox.where((m) => m.recipient == peer),
          for (final history in directions) ...?history.value,
        ]..sort((a, b) {
          final byTime = a.time.compareTo(b.time);
          if (byTime == 0 && a is Message && b is Message) {
            return a.id.compareTo(b.id);
          }
          return byTime;
        });
    final colors = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.bodyLarge!;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(textStyle.fontSize!) *
        (textStyle.height ?? 1.0);
    final composerHeight = max(40.0, lineHeight + 8);
    final status = switch (chat.connection) {
      Connection.connecting => 'Подключение…',
      Connection.online => 'На связи',
      Connection.offline => 'Соединение потеряно · повторяем',
    };
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                  child: Row(
                    children: [
                      if (Navigator.of(context).canPop()) const BackButton(),
                      CircleAvatar(
                        backgroundColor: colors.primaryContainer,
                        child: Icon(
                          Icons.forum_outlined,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              peerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text(
                              status,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Видеозвонок',
                        icon: const Icon(Icons.videocam_outlined),
                        onPressed: chat.connection == Connection.online
                            ? () => ref.read(videoProvider).dial(peer)
                            : null,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: entries.isEmpty
                      ? Center(
                          child: Text(
                            chat.connection == Connection.online
                                ? 'Сообщений пока нет'
                                : status,
                          ),
                        )
                      : ListView.builder(
                          key: _listKey,
                          controller: _scroll,
                          reverse: true,
                          padding: const EdgeInsets.all(16),
                          itemCount: entries.length,
                          itemBuilder: (context, index) {
                            final entry = entries[entries.length - 1 - index];
                            if (entry is CallEntry) {
                              return _CallBubble(call: entry);
                            }
                            final message = entry as Message;
                            final mine = message.sender == chat.number;
                            final bubble = _Bubble(
                              status: mine ? progress.status(message.id) : null,
                              message: message,
                              mine: mine,
                              author: mine ? (names[null] ?? 'Вы') : peerName,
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
                  const Text('Не удалось загрузить историю звонков'),
                if (_sendFailed)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Не удалось отправить. Попробуйте ещё раз.',
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _draft,
                          textAlignVertical: TextAlignVertical.center,
                          decoration: InputDecoration(
                            constraints: BoxConstraints.tightFor(
                              height: composerHeight,
                            ),
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                            hintText: 'Сообщение',
                            border: const OutlineInputBorder(),
                            counterText: '',
                          ),
                          expands: true,
                          maxLines: null,
                          maxLength: 2000,
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _draft,
                        builder: (context, value, _) => FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: Size(64, composerHeight),
                          ),
                          onPressed: value.text.trim().isEmpty || _sending
                              ? null
                              : _send,
                          child: const Text('Отправить'),
                        ),
                      ),
                    ],
                  ),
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
    return Icon(
      icon,
      semanticLabel: label,
      size: 16,
      color: status == MessageStatus.read
          ? const Color(0xFF00FFFF)
          : ink.withValues(alpha: .65),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.mine,
    required this.author,
    required this.status,
  });
  final MessageStatus? status;
  final String author;
  final Message message;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final time = message.time;
    final clock =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    final ink = mine ? colors.onPrimaryContainer : colors.onSurface;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: .84,
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: mine
                  ? colors.primaryContainer
                  : colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: mine ? colors.primaryContainer : colors.outlineVariant,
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
                        '$author · $clock',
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
                SelectionArea(
                  child: Text(message.text, style: TextStyle(color: ink)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
