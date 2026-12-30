import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'deferred.dart';
import 'offline.dart';
import 'link_draft.dart';
import 'links.dart';
import 'message_composer.dart';
import 'message_edit.dart';
import 'photo_transfer.dart';
import 'secure_messages.dart';

class EditComposer extends ConsumerStatefulWidget {
  const EditComposer(this.target, this.close, {super.key});
  final ComposerTarget target;
  final VoidCallback close;

  @override
  ConsumerState<EditComposer> createState() => _EditComposerState();
}

class _EditComposerState extends ConsumerState<EditComposer> {
  late final draft = chatDraft(ref);
  final focus = FocusNode();
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final target = widget.target;
    final id = target.linkId;
    var original = target.text;
    LinkContent? previous;
    if (id != null) {
      busy = true;
      try {
        final content = await ref.read(linkContentProvider(id).future);
        if (!mounted) return;
        if (content == null) throw const FormatException();
        original = content.text;
        previous = content;
      } catch (_) {
        if (mounted) {
          widget.close();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Ссылка пока недоступна на этом устройстве.'),
            ),
          );
        }
        return;
      }
    }
    draft.value = TextEditingValue(
      text: original,
      selection: TextSelection.collapsed(offset: original.length),
    );
    if (previous != null) draft.restorePreview(previous);
    if (busy) setState(() => busy = false);
    focus.requestFocus();
  }

  Future<void> save() async {
    final value = draft.text.trim();
    if (busy || value.isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      switch (widget.target) {
        case QueuedEdit(:final queue, :final job):
          await queue.edit(
            job,
            value,
            link: draft.url == null ? null : draft.content,
            needsPreview: draft.needsPreview,
          );
        case EditTarget target:
          if (ref.read(offlineProvider) != null &&
              ref.read(directChatProvider).connection != Connection.online) {
            await ref
                .read(deferredProvider(target.sender).notifier)
                .edit(target, value, draft.url == null ? null : draft.content);
            break;
          }
          final submit = ref.read(saveEditProvider);
          final link = draft.url == null ? null : await draft.resolve();
          if (!mounted) return;
          await submit(target, value, link);
      }
      if (mounted) widget.close();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = switch (e) {
          EditConflict() =>
            'Сообщение изменилось или недоступно. Откройте его заново.',
          MissingMessagingKey() =>
            'Не удалось зашифровать правку. Попробуйте позже.',
          _ => 'Не удалось сохранить изменения. Попробуйте ещё раз.',
        };
      });
    }
  }

  @override
  void dispose() {
    draft.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MessageComposer(
    controller: draft,
    focusNode: focus,
    editing: true,
    reply: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Редактирование сообщения'),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    onCancelReply: busy ? null : widget.close,
    sending: busy,
    onSend: save,
  );
}
