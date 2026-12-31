import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'link_cover.dart';
import 'link_service.dart';
import 'links.dart';
import 'chat.dart';
import 'groups.dart';
import 'outbox.dart';

class LinkDraft extends TextEditingController {
  LinkDraft(this.lookup, {this.pickCover = pickLinkCover, this.saved = false}) {
    addListener(_changed);
  }
  final bool saved;
  final Future<Map<String, dynamic>> Function(Uri) lookup;
  final Future<Uint8List?> Function() pickCover;
  bool picking = false;
  Timer? _timer;
  Uri? url;
  bool dismissed = false, loading = false;
  int _revision = 0;
  LinkContent? _preview;
  static const _maxCovers = 8;
  final _covers = <Uint8List>[];
  int _selected = 0;
  int get coverCount => _covers.length;
  int get coverIndex => _selected;
  bool get needsPreview => loading && !dismissed && _covers.isEmpty;
  Future<void>? _pending;

  Future<void> chooseCover() async {
    if (picking || dismissed || url == null) return;
    final revision = _revision;
    picking = true;
    notifyListeners();
    try {
      final bytes = await pickCover();
      if (revision != _revision || bytes == null) return;
      final index = _covers.indexWhere((cover) => listEquals(cover, bytes));
      if (index >= 0) {
        _selected = index;
      } else {
        if (_covers.length == _maxCovers) _covers.removeLast();
        _covers.add(bytes);
        _selected = _covers.length - 1;
      }
    } finally {
      if (revision == _revision) {
        picking = false;
        notifyListeners();
      }
    }
  }

  void moveCover(int step) {
    if (dismissed || _covers.length < 2) return;
    _selected = (_selected + step) % _covers.length;
    notifyListeners();
  }

  void _addCover(Uint8List? bytes) {
    if (bytes == null ||
        _covers.length >= _maxCovers ||
        _covers.any((cover) => listEquals(cover, bytes))) {
      return;
    }
    _covers.add(bytes);
  }

  // An edit can be saved before the lookup completes, or entirely offline.
  void restorePreview(LinkContent previous) {
    if (previous.first != url) return;
    if (!previous.preview) {
      dismiss();
      return;
    }
    _preview = previous;
    _addCover(previous.image);
    notifyListeners();
  }

  void _changed() {
    final first = linksIn(text, saved: saved).firstOrNull;
    // Keep bare domains inside private notes local. As in other chats,
    // a preview is requested only for an explicit web address.
    final current = first != null && (!saved || isExplicitLink(text, first))
        ? first.uri
        : null;
    if (url == current) return;
    url = current;
    _timer?.cancel();
    _pending = null;
    _preview = null;
    _covers.clear();
    picking = false;
    _selected = 0;
    dismissed = false;
    loading = current != null;
    final revision = ++_revision;
    if (current != null) {
      _timer = Timer(
        const Duration(milliseconds: 700),
        () => _pending = _load(current, revision),
      );
    }
  }

  Future<void> _load(Uri uri, int revision) async {
    Map<String, dynamic> result;
    try {
      result = await lookup(uri).timeout(const Duration(seconds: 13));
    } catch (_) {
      result = {};
    }
    if (_revision != revision) return;
    final primary = LinkContent.fromPreview(text.trim(), result);
    if (result.isNotEmpty || _preview == null) _preview = primary;
    _addCover(primary.image);
    if (result['alternatives'] case final List alternatives) {
      for (final encoded in alternatives.take(_maxCovers - 1)) {
        _addCover(
          LinkContent.fromPreview(text.trim(), {'image': encoded}).image,
        );
      }
    }
    loading = false;
    notifyListeners();
  }

  void dismiss() {
    _revision++;
    _timer?.cancel();
    dismissed = true;
    picking = false;
    loading = false;
    _pending = null;
    notifyListeners();
  }

  LinkContent get content => dismissed
      ? LinkContent(text.trim(), preview: false, saved: saved)
      : LinkContent(
          text.trim(),
          saved: saved,
          title: _preview?.title ?? '',
          description: _preview?.description ?? '',
          image: _covers.isEmpty ? null : _covers[_selected],
        );

  Future<LinkContent> resolve() async {
    final original = text.trim();
    final revision = _revision;
    if (needsPreview) {
      _timer?.cancel();
      await (_pending ??= _load(url!, revision));
    }
    if (revision != _revision || original != text.trim()) {
      throw FormatException(strings.theTextHasChanged);
    }
    return content;
  }

  Future<void> send(
    WidgetRef ref, {
    int? peer,
    GroupSession? session,
    String? replyTo,
  }) async {
    final owner = ref.read(directChatProvider).number;
    if (owner == null) throw FormatException(strings.missingContactNumber);
    await ref
        .read(outboxProvider(owner).notifier)
        .enqueue(
          peer: peer,
          session: session,
          replyTo: replyTo,
          body: text.trim(),
          link: url == null ? null : content,
          needsPreview: needsPreview,
        );
  }

  @override
  void dispose() {
    _revision++;
    _timer?.cancel();
    super.dispose();
  }
}

LinkDraft chatDraft(WidgetRef ref, {bool saved = false}) => LinkDraft((
  uri,
) async {
  if (saved && ref.read(directChatProvider).connection != Connection.online) {
    return {};
  }
  return await ref.read(linkServiceProvider)?.preview(uri, choices: true) ?? {};
}, saved: saved);

class DraftPreview extends StatelessWidget {
  const DraftPreview(this.draft, {required this.sending, super.key});
  final LinkDraft draft;
  final bool sending;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) {
      final uri = draft.url;
      if (uri == null || draft.dismissed) return const SizedBox.shrink();
      final data = draft.content;
      final multiple = draft.coverCount > 1;
      final canPick = multiple && !sending;
      var distance = 0.0;
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: canPick ? (_) => distance = 0 : null,
          onHorizontalDragUpdate: canPick
              ? (event) => distance += event.delta.dx
              : null,
          onHorizontalDragEnd: canPick
              ? (_) {
                  if (distance.abs() >= 24) {
                    draft.moveCover(distance < 0 ? 1 : -1);
                  }
                }
              : null,
          child: LayoutBuilder(
            builder: (context, bounds) => Row(
              children: [
                SizedBox(
                  width: multiple
                      ? (bounds.maxWidth * 0.34).clamp(50.0, 144.0)
                      : 42,
                  height: multiple ? 80 : 42,
                  child: draft.needsPreview
                      ? const Center(
                          child: SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : data.image == null
                      ? const Icon(Icons.link)
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.memory(
                            data.image!,
                            fit: multiple ? BoxFit.contain : BoxFit.cover,
                            cacheWidth: multiple ? 320 : 100,
                            errorBuilder: (_, _, _) => const Icon(Icons.link),
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        uri.host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      Text(
                        data.title.isEmpty
                            ? (draft.loading
                                  ? context.strings.loading
                                  : context.strings.labelLinkDetail)
                            : data.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (multiple)
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: context.strings.previousCover,
                                onPressed: canPick
                                    ? () => draft.moveCover(-1)
                                    : null,
                                icon: const Icon(Icons.chevron_left),
                              ),
                              Text(
                                '${draft.coverIndex + 1} / ${draft.coverCount}',
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                              IconButton(
                                tooltip: context.strings.nextCover,
                                onPressed: canPick
                                    ? () => draft.moveCover(1)
                                    : null,
                                icon: const Icon(Icons.chevron_right),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.strings.chooseCoverFromDevice,
                  onPressed: sending || draft.picking
                      ? null
                      : () async {
                          try {
                            await draft.chooseCover();
                          } catch (error) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  error is FormatException
                                      ? error.message
                                      : context.strings.couldNotOpenThePhoto,
                                ),
                              ),
                            );
                          }
                        },
                  icon: draft.picking
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_photo_alternate_outlined),
                ),
                IconButton(
                  tooltip: context.strings.removePreview,
                  onPressed: sending ? null : draft.dismiss,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
