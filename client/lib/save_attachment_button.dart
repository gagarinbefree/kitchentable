import 'package:material_ui/material_ui.dart';

import 'localization.dart';

class SaveAttachmentButton extends StatefulWidget {
  const SaveAttachmentButton({
    required this.save,
    required this.tooltip,
    this.color,
    super.key,
  });
  final Future<String?> Function() save;
  final String tooltip;
  final Color? color;

  @override
  State<SaveAttachmentButton> createState() => _SaveAttachmentButtonState();
}

class _SaveAttachmentButtonState extends State<SaveAttachmentButton> {
  bool busy = false;

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    String? message;
    try {
      message = await widget.save();
    } on FormatException catch (error) {
      message = error.message;
    } catch (_) {
      message = strings.couldNotSaveTheFile;
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (message != null) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: widget.tooltip,
    onPressed: busy ? null : _save,
    color: widget.color,
    icon: busy
        ? SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: widget.color,
            ),
          )
        : const Icon(Icons.download_outlined),
  );
}
