import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_file.dart';
import 'open_document_io.dart'
    if (dart.library.js_interop) 'open_document_web.dart';
import 'photo_transfer.dart';

class DocumentTile extends ConsumerWidget {
  const DocumentTile(
    this.id,
    this.file, {
    required this.mine,
    required this.ink,
    required this.sentAt,
    super.key,
  });
  final String id;
  final ChatFile file;
  final bool mine;
  final Color ink;
  final DateTime? sentAt;

  IconData get icon => switch (file.name.split('.').last.toLowerCase()) {
    'pdf' => Icons.picture_as_pdf_outlined,
    'zip' || 'rar' || '7z' || 'gz' || 'tar' => Icons.folder_zip_outlined,
    'xls' || 'xlsx' || 'ods' || 'csv' => Icons.table_chart_outlined,
    'txt' || 'rtf' || 'doc' || 'docx' || 'odt' => Icons.description_outlined,
    _ => Icons.insert_drive_file_outlined,
  };

  Future<void> open(BuildContext context, WidgetRef ref) async {
    try {
      await openDocument(ref.read(photoStorageProvider), id, file);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось открыть файл')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final available = ref.watch(documentAvailableProvider(id));
    final ready = available.value == true;
    final sync = ref.watch(photoSyncProvider);
    final receipt = mine ? ref.watch(photoReceiptProvider(id)).value : null;
    final expired =
        sentAt != null &&
        DateTime.now().difference(sentAt!) >= const Duration(days: 7);
    Widget card(double? progress, String? error) {
      final status = ready
          ? receipt == null
                ? null
                : 'Доставлено ${receipt.saved} из ${receipt.total}'
          : available.isLoading
          ? null
          : expired
          ? 'Срок хранения истёк'
          : error != null
          ? '$error · Повторить'
          : mine || available.hasError
          ? 'Файл недоступен'
          : progress == null
          ? 'Ожидание'
          : '${(100 * progress).round()}%';
      return InkWell(
        onTap: ready
            ? () => open(context, ref)
            : error != null && !expired
            ? sync?.run
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Icon(icon, color: ink, size: 30),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      style: TextStyle(color: ink),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      [file.sizeLabel, ?status].join(' · '),
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: ink),
                    ),
                    if (!ready && progress != null)
                      LinearProgressIndicator(value: progress, color: ink),
                  ],
                ),
              ),
              if (ready)
                Icon(
                  kIsWeb ? Icons.download : Icons.open_in_new,
                  size: 20,
                  color: ink,
                  semanticLabel: kIsWeb ? 'Скачать файл' : 'Открыть файл',
                ),
            ],
          ),
        ),
      );
    }

    if (ready || sync == null) return card(null, null);
    return ListenableBuilder(
      listenable: sync,
      builder: (_, _) => card(sync.progress[id], sync.errors[id]),
    );
  }
}
