import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'link_service.dart';
import 'links.dart';
import 'photo_transfer.dart';

class LinkDraft extends TextEditingController {
  LinkDraft(this.lookup) {
    addListener(_changed);
  }
  final Future<Map<String, dynamic>> Function(Uri) lookup;
  Timer? _timer;
  Uri? url;
  bool dismissed = false, loading = false;
  int _revision = 0;
  Map<String, dynamic> _fields = {};
  Future<void>? _pending;
  PreparedLink? _retry;
  String? _retryReply;

  void _changed() {
    final current = linksIn(text).firstOrNull?.uri;
    if (url == current) return;
    url = current;
    _timer?.cancel();
    _pending = null;
    _fields = {};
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
      result = await lookup(uri).timeout(const Duration(seconds: 7));
    } catch (_) {
      result = {};
    }
    if (_revision != revision) return;
    _fields = result;
    loading = false;
    notifyListeners();
  }

  void dismiss() {
    _revision++;
    _timer?.cancel();
    dismissed = true;
    loading = false;
    _pending = null;
    notifyListeners();
  }

  LinkContent get content => dismissed
      ? LinkContent(text.trim(), preview: false)
      : LinkContent.fromPreview(text.trim(), _fields);

  Future<LinkContent> resolve() async {
    final original = text.trim();
    final revision = _revision;
    if (loading) {
      _timer?.cancel();
      await (_pending ??= _load(url!, revision));
    }
    if (revision != _revision || original != text.trim()) {
      throw const FormatException('Текст изменился');
    }
    return content;
  }

  Future<void> send(
    WidgetRef ref, {
    int? peer,
    String? group,
    String? replyTo,
  }) async {
    final service = ref.read(linkServiceProvider);
    if (service == null) throw const FormatException('Нет подключения');
    final disk = ref.read(photoStorageProvider);
    final original = (await resolve()).text;
    var link = _retry;
    if (link == null ||
        link.content.text != original ||
        _retryReply != replyTo ||
        link.content.preview == dismissed) {
      link = await service.prepare(
        content,
        peer: peer,
        group: group,
        replyTo: replyTo,
      );
      _retry = link;
      _retryReply = replyTo;
    }
    try {
      await service.publish(link, disk);
      _retry = null;
    } on LinkConflict {
      _retry = null;
      rethrow;
    }
  }

  @override
  void dispose() {
    _revision++;
    _timer?.cancel();
    super.dispose();
  }
}

LinkDraft chatDraft(WidgetRef ref) => LinkDraft(
  (uri) async => await ref.read(linkServiceProvider)?.preview(uri) ?? {},
);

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
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 42,
              child: draft.loading
                  ? const Center(
                      child: SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : data.image == null
                  ? const Icon(Icons.link)
                  : Image.memory(
                      data.image!,
                      fit: BoxFit.cover,
                      cacheWidth: 100,
                      errorBuilder: (_, _, _) => const Icon(Icons.link),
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
                        ? (draft.loading ? 'Загрузка…' : 'Ссылка')
                        : data.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Убрать предпросмотр',
              onPressed: sending ? null : draft.dismiss,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      );
    },
  );
}
