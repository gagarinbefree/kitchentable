import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';

Future<void> chooseLanguage(BuildContext context, WidgetRef ref) async {
  final current = ref.read(languageProvider);
  final choice = await showDialog<Locale>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: Text(dialog.strings.appLanguage),
      children: [
        for (final entry in languageNames.entries)
          ListTile(
            title: Text(entry.value),
            selected: current == entry.key,
            trailing: current == entry.key ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(dialog, entry.key),
          ),
      ],
    ),
  );
  if (choice == null || !context.mounted) return;
  try {
    await ref.read(languageProvider.notifier).select(choice);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.strings.languageSaveFailed)),
      );
    }
  }
}
