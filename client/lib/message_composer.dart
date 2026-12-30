import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'link_draft.dart';

class MessageComposer extends StatelessWidget {
  const MessageComposer({
    this.attachment,
    this.reply,
    this.onCancelReply,
    this.editing = false,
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
  final bool editing;
  final FocusNode? focusNode;
  final TextEditingController controller;
  final bool sending;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (reply != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(child: reply!),
                  IconButton(
                    tooltip: editing
                        ? context.strings.cancelEditing
                        : context.strings.cancelReply,
                    onPressed: onCancelReply,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          if (controller case final LinkDraft draft)
            DraftPreview(draft, sending: sending),
          TextField(
            readOnly: editing && sending,
            controller: controller,
            focusNode: focusNode,
            decoration: InputDecoration(
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              hintText: context.strings.message,
              border: OutlineInputBorder(),
              counterText: '',
            ),
            minLines: 1,
            maxLines: 4,
            maxLength: 2000,
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, bounds) => Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (reply == null && attachment != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (bounds.maxWidth - 48).clamp(0, maxWidth),
                    ),
                    child: FittedBox(fit: BoxFit.scaleDown, child: attachment!),
                  )
                else
                  const SizedBox.shrink(),
                Flexible(
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, value, _) {
                      final choosingCover =
                          controller is LinkDraft &&
                          (controller as LinkDraft).picking;
                      final send =
                          value.text.trim().isEmpty || sending || choosingCover
                          ? null
                          : onSend;
                      return LayoutBuilder(
                        builder: (context, constraints) {
                          if (constraints.maxWidth < 144) {
                            return IconButton.filled(
                              tooltip: context.strings.send,
                              onPressed: send,
                              icon: const Icon(Icons.send),
                            );
                          }
                          return FilledButton(
                            onPressed: send,
                            child: Text(context.strings.send),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
