import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'photo_transfer.dart';

Future<void> openPhoto(BuildContext context, Uint8List bytes) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Фото')),
          body: Center(
            child: InteractiveViewer(
              maxScale: 5,
              child: Image.memory(bytes, cacheWidth: 1800, fit: BoxFit.contain),
            ),
          ),
        ),
      ),
    );

class AttachPhoto extends ConsumerStatefulWidget {
  const AttachPhoto({this.peer, this.group, super.key});
  final int? peer;
  final String? group;
  @override
  ConsumerState<AttachPhoto> createState() => _AttachPhotoState();
}

class _AttachPhotoState extends ConsumerState<AttachPhoto> {
  String? pending;
  bool choosing = false;
  Future<void> pick(PhotoSync sync) async {
    setState(() => choosing = true);
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'Фото',
            extensions: ['jpg', 'jpeg', 'png', 'webp'],
            mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
            uniformTypeIdentifiers: [
              'public.jpeg',
              'public.png',
              'org.webmproject.webp',
            ],
          ),
        ],
      );
      if (file == null || !mounted) return;
      if (await file.length() > maxPhotoSize) {
        throw const FormatException('Выберите фото до 10 МБ');
      }
      final bytes = await file.readAsBytes();
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final desc = await ui.ImageDescriptor.encoded(buffer);
        try {
          if (desc.width * desc.height > 64000000) {
            throw const FormatException('Слишком большое разрешение фото');
          }
        } finally {
          desc.dispose();
        }
      } finally {
        buffer.dispose();
      }
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Отправить фото?'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: Image.memory(bytes, cacheWidth: 640, fit: BoxFit.contain),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Отправить'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final id = await sync.enqueue(
        bytes,
        peer: widget.peer,
        group: widget.group,
      );
      if (mounted) setState(() => pending = id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException
                  ? e.message
                  : 'Не удалось открыть фото. Выберите JPEG, PNG или WebP.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(photoSyncProvider);
    final button = IconButton(
      tooltip: 'Прикрепить фото',
      icon: const Icon(Icons.attach_file),
      onPressed: sync == null || choosing ? null : () => pick(sync),
    );
    if (sync == null || pending == null) return button;
    return ListenableBuilder(
      listenable: sync,
      builder: (_, child) {
        final p = sync.progress[pending], error = sync.errors[pending];
        if (error != null) {
          return IconButton(
            tooltip: '$error · Повторить',
            onPressed: sync.run,
            icon: const Icon(Icons.refresh),
          );
        }
        if (p != null) {
          return SizedBox(
            width: 48,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${(100 * p).round()}%'),
                LinearProgressIndicator(value: p),
              ],
            ),
          );
        }
        return child!;
      },
      child: button,
    );
  }
}

class PhotoTile extends ConsumerWidget {
  const PhotoTile(this.id, {this.mine = false, super.key});
  final String id;
  final bool mine;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = ref.watch(photoBytesProvider(id)).value;
    final sync = ref.watch(photoSyncProvider);
    final receipt = mine ? ref.watch(photoReceiptProvider(id)).value : null;
    if (bytes != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => openPhoto(context, bytes),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 244, maxHeight: 210),
              child: Image.memory(
                bytes,
                semanticLabel: 'Открыть фото',
                cacheWidth: 480,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) =>
                    const Text('Не удалось показать фото'),
              ),
            ),
          ),
          if (receipt != null)
            Text(
              'Доставлено ${receipt.saved} из ${receipt.total}',
              style: Theme.of(context).textTheme.labelSmall,
            ),
        ],
      );
    }
    if (sync == null) return const Text('Фото · Ожидание подключения');
    return ListenableBuilder(
      listenable: sync,
      builder: (_, _) {
        final p = sync.progress[id], error = sync.errors[id];
        if (error != null) {
          return TextButton(
            onPressed: sync.run,
            child: Text('$error · Повторить'),
          );
        }
        return Text(
          p == null
              ? 'Фото · Ожидание'
              : 'Загрузка фото · ${(100 * p).round()}%',
        );
      },
    );
  }
}

class SavedPhotos extends ConsumerStatefulWidget {
  const SavedPhotos({super.key});
  @override
  ConsumerState<SavedPhotos> createState() => _SavedPhotosState();
}

class _SavedPhotosState extends ConsumerState<SavedPhotos> {
  late final items = ref
      .read(photoStorageProvider)
      .keys()
      .then(
        (ks) => ks
            .where((k) => k.startsWith('image-'))
            .map((k) => k.substring(6))
            .toList(),
      );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Сохранённые фото')),
    body: FutureBuilder<List<String>>(
      future: items,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Не удалось открыть фото'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final ids = snapshot.requireData;
        if (ids.isEmpty) {
          return const Center(child: Text('Пока нет сохранённых фото'));
        }
        return GridView.builder(
          padding: const EdgeInsets.all(8),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 200,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
          ),
          itemCount: ids.length,
          itemBuilder: (_, i) => PhotoTile(ids[i]),
        );
      },
    ),
  );
}
