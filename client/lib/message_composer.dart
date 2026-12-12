import 'dart:math' show max;

import 'package:material_ui/material_ui.dart';

class MessageComposer extends StatelessWidget {
  const MessageComposer({
    this.attachment,
    this.reply,
    this.onCancelReply,
    this.focusNode,
    required this.controller,
    required this.sending,
    required this.onSend,
    super.key,
  });

  static const maxWidth = 740.0;
  final Widget? attachment;
  final Widget? reply;
  final VoidCallback? onCancelReply;
  final FocusNode? focusNode;
  final TextEditingController controller;
  final bool sending;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.bodyLarge!;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(textStyle.fontSize!) *
        (textStyle.height ?? 1.0);
    final composerHeight = max(40.0, lineHeight + 8);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (reply != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(child: reply!),
                    IconButton(
                      tooltip: 'Отменить ответ',
                      onPressed: onCancelReply,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
            Row(
              children: [
                if (reply == null) ?attachment,
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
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
                  valueListenable: controller,
                  builder: (context, value, _) => FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: Size(64, composerHeight),
                    ),
                    onPressed: value.text.trim().isEmpty || sending
                        ? null
                        : onSend,
                    child: const Text('Отправить'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
