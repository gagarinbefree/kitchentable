import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'localization.dart';
import 'interface_scale.dart';
import 'links.dart';
import 'photo_transfer.dart';

Future<void> openSite(BuildContext context, Uri uri) async {
  if (webAddress(uri.toString()) == null) return;
  try {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      if (await const MethodChannel('kitchentable/links')
              .invokeMethod<bool>('open', uri.toString()) ==
          true) {
        return;
      }
    } else if (await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    )) {
      return;
    }
  } catch (_) {
    // Keep the chat open if the platform cannot handle web addresses.
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(strings.couldNotOpenTheLink)));
  }
}

class LinkTile extends ConsumerStatefulWidget {
  const LinkTile(this.id, {required this.mine, required this.ink, super.key});
  final String id;
  final bool mine;
  final Color ink;
  @override
  ConsumerState<LinkTile> createState() => _LinkTileState();
}

// ListView also builds off-screen items. Only acknowledge a displayed, durable link.
class _LinkTileState extends ConsumerState<LinkTile>
    with WidgetsBindingObserver {
  ScrollPosition? _scroll;
  bool _scheduled = false, _seen = false;
  PhotoSync? _sync;
  LinkContent? _content;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scroll?.removeListener(_check);
    _scroll = Scrollable.maybeOf(context)?.position;
    _scroll?.addListener(_check);
    ModalRoute.isCurrentOf(context);
    _check();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  void _check() {
    if (_seen || widget.mine || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _scheduled = false;
      if (!mounted ||
          _seen ||
          _content == null ||
          _sync == null ||
          ModalRoute.isCurrentOf(context) != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      final box = context.findRenderObject() as RenderBox?;
      final viewport =
          Scrollable.maybeOf(context)?.context.findRenderObject() as RenderBox?;
      if (box == null ||
          !box.attached ||
          !box.hasSize ||
          viewport == null ||
          !viewport.hasSize) {
        return;
      }
      final visible = screenBounds(viewport).overlaps(screenBounds(box));
      if (!visible) return;
      _seen = true;
      try {
        await _sync!.markLinkRead(widget.id);
      } catch (_) {
        _seen = false;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll?.removeListener(_check);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(linkContentProvider(widget.id));
    _sync = ref.watch(photoSyncProvider);
    final content = _content = local.asData?.value;
    if (content == null) {
      final sync = _sync;
      if (sync == null || widget.mine || local.hasError) {
        return Text(context.strings.linkUnavailableOnThisDevice);
      }
      return ListenableBuilder(
        listenable: sync,
        builder: (_, _) => TextButton.icon(
          icon: const Icon(Icons.link),
          onPressed: sync.run,
          label: Text(
            sync.errors.containsKey(widget.id)
                ? context.strings.downloadAgain
                : context.strings.loadingLink,
          ),
        ),
      );
    }
    _check();
    return LinkCard(content, ink: widget.ink);
  }
}

class LinkCard extends StatefulWidget {
  const LinkCard(this.content, {required this.ink, super.key});
  final LinkContent content;
  final Color ink;
  @override
  State<LinkCard> createState() => _LinkCardState();
}

class _LinkCardState extends State<LinkCard> {
  final _taps = <TapGestureRecognizer>[];

  @override
  void initState() {
    super.initState();
    _bindLinks();
  }

  @override
  void didUpdateWidget(LinkCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Keep an active tap alive across rebuilds of the same message.
    if (oldWidget.content.text != widget.content.text ||
        oldWidget.content.saved != widget.content.saved) {
      _clear();
      _bindLinks();
    }
  }

  void _bindLinks() {
    for (final link in widget.content.links) {
      _taps.add(
        TapGestureRecognizer()..onTap = () => openSite(context, link.uri),
      );
    }
  }

  void _clear() {
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.content;
    final ink = widget.ink;
    final first = data.first;
    final spans = <InlineSpan>[];
    var start = 0;
    for (final (index, match) in data.links.indexed) {
      spans.add(TextSpan(text: data.text.substring(start, match.start)));
      spans.add(
        TextSpan(
          text: data.text.substring(match.start, match.end),
          recognizer: _taps[index],
          style: TextStyle(
            decoration: TextDecoration.underline,
            decorationColor: ink,
          ),
        ),
      );
      start = match.end;
    }
    spans.add(TextSpan(text: data.text.substring(start)));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectionArea(
          child: Text.rich(
            TextSpan(children: spans),
            style: TextStyle(color: ink),
          ),
        ),
        if (data.preview)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Material(
              color: ink.withValues(alpha: .07),
              borderRadius: BorderRadius.circular(5),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => openSite(context, first),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (data.image != null)
                      Image.memory(
                        data.image!,
                        height: 140,
                        fit: BoxFit.cover,
                        cacheWidth: 640,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.link, size: 17, color: ink),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  first.host,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelMedium
                                      ?.copyWith(color: ink),
                                ),
                              ),
                              Icon(Icons.open_in_new, size: 15, color: ink),
                            ],
                          ),
                          if (data.title.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                data.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(color: ink),
                              ),
                            ),
                          if (data.description.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                data.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: ink),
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
      ],
    );
  }
}
