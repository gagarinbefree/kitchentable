import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'activity_bar.dart';
import 'camera_photo.dart';
import 'chat_file.dart';
import 'open_document_io.dart'
    if (dart.library.js_interop) 'open_document_web.dart';
import 'photo_transfer.dart';
import 'save_attachment_button.dart';
import 'photo_validation.dart';
import 'round_video.dart';

Future<void> openPhoto(BuildContext context, String id) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: const Text('Фото'),
            actions: [
              Consumer(
                builder: (context, ref, _) {
                  final bytes = ref.watch(photoBytesProvider(id)).value;
                  if (bytes == null) return const SizedBox.shrink();
                  return SaveAttachmentButton(
                    tooltip: 'Сохранить в галерею',
                    save: () => savePhoto(id, bytes),
                  );
                },
              ),
            ],
          ),
          body: Consumer(
            builder: (_, ref, _) {
              final photo = ref.watch(photoBytesProvider(id));
              final bytes = photo.asData?.value;
              return Center(
                child: bytes == null
                    ? (photo.isLoading
                          ? const CircularProgressIndicator()
                          : const Text('Фото недоступно'))
                    : InteractiveViewer(
                        maxScale: 5,
                        child: Image.memory(
                          bytes,
                          cacheWidth: 1800,
                          fit: BoxFit.contain,
                        ),
                      ),
              );
            },
          ),
        ),
      ),
    );

class AttachPhoto extends ConsumerStatefulWidget {
  const AttachPhoto({
    this.peer,
    this.group,
    this.createCamera = StillCamera.new,
    this.chooseDocument,
    super.key,
  });
  final StillCamera Function() createCamera;
  final Future<XFile?> Function()? chooseDocument;
  final int? peer;
  final String? group;
  @override
  ConsumerState<AttachPhoto> createState() => _AttachPhotoState();
}

class _AttachPhotoState extends ConsumerState<AttachPhoto> {
  String? pending;
  bool choosing = false;
  Future<void> record({bool voice = false}) async {
    FocusScope.of(context).unfocus();
    setState(() => choosing = true);
    try {
      final RoundRecorder recorder = voice
          ? MicrophoneRecorder()
          : CameraRecorder();
      final clip = await Navigator.push<RoundClip>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => RoundRecording(recorder: recorder, voice: voice),
        ),
      );
      if (clip == null || !mounted) return;
      final sync = ref.read(photoSyncProvider);
      if (sync == null) {
        throw const FormatException('Нет подключения. Запись не отправлена.');
      }
      final id = await sync.enqueue(
        clip.bytes,
        peer: widget.peer,
        group: widget.group,
        roundSeconds: voice ? null : clip.seconds,
        voiceSeconds: voice ? clip.seconds : null,
      );
      if (mounted) setState(() => pending = id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException
                  ? e.message
                  : voice
                  ? 'Не удалось отправить голосовое сообщение'
                  : 'Не удалось отправить видеокружок',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  void attachments() {
    FocusScope.of(context).unfocus();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('Фото'),
              subtitle: const Text('До 10 МБ'),
              onTap: () {
                Navigator.pop(sheet);
                pick();
              },
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('Файл'),
              subtitle: const Text('До 20 МБ'),
              onTap: () {
                Navigator.pop(sheet);
                pickDocument();
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> pickDocument() async {
    setState(() => choosing = true);
    try {
      final selected =
          await (widget.chooseDocument?.call() ?? selectDocument());
      if (selected == null || !mounted) return;
      final file = ChatFile(selected.name, await selected.length());
      if (!mounted) return;
      final send = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Отправить файл?'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(file.name),
              const SizedBox(height: 8),
              Text(file.sizeLabel),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Отправить'),
            ),
          ],
        ),
      );
      if (send != true || !mounted) return;
      final bytes = await selected.readAsBytes();
      if (!mounted) return;
      if (bytes.length != file.size) {
        throw const FormatException('Файл изменился. Выберите его заново.');
      }
      final sync = ref.read(photoSyncProvider);
      if (sync == null) {
        throw const FormatException('Нет подключения. Файл не отправлен.');
      }
      final id = await sync.enqueue(
        bytes,
        peer: widget.peer,
        group: widget.group,
        fileName: file.name,
      );
      if (mounted) setState(() => pending = id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException
                  ? e.message
                  : 'Не удалось прикрепить файл. Проверьте свободное место.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<void> pick({bool camera = false}) async {
    FocusScope.of(context).unfocus();
    setState(() => choosing = true);
    var errorMessage = camera
        ? 'Не удалось открыть камеру.'
        : 'Не удалось открыть выбранный файл.';
    try {
      final page = camera
          ? CameraPhotoPage(camera: widget.createCamera())
          : null;
      final bytes = page != null
          ? await Navigator.push<Uint8List>(
              context,
              MaterialPageRoute(fullscreenDialog: true, builder: (_) => page),
            )
          : await _chooseFile();
      if (bytes == null || !mounted) return;
      final sync = ref.read(photoSyncProvider);
      if (sync == null) {
        throw const FormatException('Нет подключения. Фото не отправлено.');
      }
      errorMessage = 'Не удалось сохранить фото для отправки.';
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
            content: Text(e is FormatException ? e.message : errorMessage),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<Uint8List?> _chooseFile() async {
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
    if (file == null || !mounted) return null;
    if (await file.length() > maxPhotoSize) {
      throw const FormatException('Выберите фото до 10 МБ');
    }
    final bytes = await file.readAsBytes();
    validatePhoto(bytes);
    if (!mounted) return null;
    final preview = Image.memory(bytes, cacheWidth: 640, fit: BoxFit.contain);
    var decoded = true;
    await precacheImage(
      preview.image,
      context,
      onError: (_, _) => decoded = false,
    );
    if (!decoded) {
      throw const FormatException('Не удалось прочитать изображение.');
    }
    if (!mounted) return null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Отправить фото?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: preview,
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
    return ok == true ? bytes : null;
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(photoSyncProvider);
    final button = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Прикрепить',
          icon: const Icon(Icons.attach_file),
          onPressed: sync == null || choosing ? null : attachments,
        ),
        IconButton(
          tooltip: 'Сделать фото',
          icon: const Icon(Icons.photo_camera_outlined),
          onPressed: sync == null || choosing ? null : () => pick(camera: true),
        ),
        IconButton(
          tooltip: 'Записать кружочек',
          icon: const Icon(Icons.video_camera_front_outlined),
          onPressed: sync == null || choosing ? null : record,
        ),
        IconButton(
          tooltip: 'Записать голосовое сообщение',
          icon: const Icon(Icons.mic_none),
          onPressed: sync == null || choosing
              ? null
              : () => record(voice: true),
        ),
      ],
    );
    if (choosing && ModalRoute.isCurrentOf(context) == true) {
      return const SizedBox.square(
        dimension: 32,
        child: CircularProgressIndicator(),
      );
    }
    if (sync == null || pending == null) return button;
    return ListenableBuilder(
      listenable: sync,
      builder: (_, child) {
        final p = sync.progress[pending], error = sync.errors[pending];
        if (error == documentQuotaError) {
          return TextButton.icon(
            onPressed: () => setState(() => pending = null),
            icon: const Icon(Icons.close),
            label: const Text('Лимит 200 МБ'),
          );
        }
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
                ActivityBar(value: p),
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
  const PhotoTile(
    this.id, {
    this.mine = false,
    this.roundSeconds,
    this.voiceSeconds,
    this.ink,
    super.key,
  });
  final int? roundSeconds;
  final int? voiceSeconds;
  final Color? ink;
  final String id;
  final bool mine;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seconds = voiceSeconds ?? roundSeconds;
    final voice = voiceSeconds != null;
    final label = voice
        ? 'Голосовое сообщение'
        : seconds == null
        ? 'Фото'
        : 'Видеокружок';
    final bytes = ref
        .watch(
          voice
              ? voiceBytesProvider(id)
              : seconds == null
              ? photoBytesProvider(id)
              : videoBytesProvider(id),
        )
        .value;
    final sync = ref.watch(photoSyncProvider);
    final receipt = mine ? ref.watch(photoReceiptProvider(id)).value : null;
    if (bytes != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: mine && seconds != null
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (seconds != null)
            RoundPlayer(
              key: ValueKey(id),
              voice: voice,
              ink: ink,
              clip: (bytes: bytes, seconds: seconds),
            )
          else
            InkWell(
              onTap: () => openPhoto(context, id),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 244,
                  maxHeight: 210,
                ),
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
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: ink),
            ),
        ],
      );
    }
    if (sync == null) return Text('$label · Ожидание подключения');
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
        if (p == null) return Text('$label · Ожидание');
        return SizedBox(
          width: 180,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$label · ${(100 * p).round()}%', style: TextStyle(color: ink)),
              const SizedBox(height: 4),
              ActivityBar(value: p, color: ink),
            ],
          ),
        );
      },
    );
  }
}

class SavedPhotos extends ConsumerWidget {
  const SavedPhotos({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(savedPhotosProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Сохранённые фото')),
      body: Builder(
        builder: (context) {
          if (snapshot.hasError) {
            return const Center(child: Text('Не удалось открыть фото'));
          }
          if (!snapshot.hasValue) {
            return const Center(child: CircularProgressIndicator());
          }
          final ids = snapshot.requireValue;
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
}
