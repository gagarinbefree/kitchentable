import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show GestureBinding, PointerScrollEvent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'avatars.dart';
import 'camera_photo.dart';
import 'photo_validation.dart';

// Center and source rectangle are in image pixels, independent of screen size.
class AvatarCrop {
  AvatarCrop(this.width, this.height) : center = Offset(width / 2, height / 2);
  final int width, height;
  Offset center;
  double scale = 1;
  double get side => math.min(width, height) / scale;
  Rect get source => Rect.fromCenter(center: center, width: side, height: side);
  void move(Offset delta) {
    final next = center - delta * side;
    final r = side / 2;
    center = Offset(next.dx.clamp(r, width - r), next.dy.clamp(r, height - r));
  }

  void zoom(double value, [Offset anchor = Offset.zero]) {
    final before = side;
    scale = value.clamp(1.0, 6.0);
    center += anchor * (before - side);
    move(Offset.zero);
  }
}

Uint8List _jpeg(Uint8List rgba) {
  final image = img.Image.fromBytes(
    width: 256,
    height: 256,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    order: img.ChannelOrder.rgba,
  );
  for (final q in [88, 75, 60]) {
    final bytes = img.encodeJpg(
      image,
      quality: q,
      chroma: img.JpegChroma.yuv420,
    );
    if (bytes.length <= 65536) return bytes;
  }
  throw FormatException(strings.couldNotCompressThePhoto);
}

Future<Uint8List> _render(ui.Image photo, Rect source) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(Colors.white, BlendMode.src);
  canvas.drawImageRect(
    photo,
    source,
    const Rect.fromLTWH(0, 0, 256, 256),
    Paint()..filterQuality = FilterQuality.high,
  );
  final picture = recorder.endRecording();
  final result = await picture.toImage(256, 256);
  picture.dispose();
  try {
    final bytes = (await result.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    return await compute(_jpeg, Uint8List.sublistView(bytes));
  } finally {
    result.dispose();
  }
}

class AvatarEditor extends ConsumerStatefulWidget {
  const AvatarEditor({
    required this.id,
    this.initialImage,
    this.onSave,
    super.key,
  });
  final AvatarId id;
  final ui.Image? initialImage;
  final Future<void> Function(Uint8List?)? onSave;
  @override
  ConsumerState<AvatarEditor> createState() => _AvatarEditorState();
}

class _AvatarEditorState extends ConsumerState<AvatarEditor> {
  ui.Image? photo;
  AvatarCrop? crop;
  bool busy = false;
  String? error;
  double startScale = 1;
  @override
  void initState() {
    super.initState();
    if (widget.initialImage case final image?) _setPhoto(image);
  }

  void _setPhoto(ui.Image next) {
    photo?.dispose();
    photo = next;
    crop = AvatarCrop(next.width, next.height);
  }

  @override
  void dispose() {
    photo?.dispose();
    super.dispose();
  }

  Future<void> choose(bool camera) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      Uint8List? bytes;
      if (camera) {
        bytes = await Navigator.push<Uint8List>(
          context,
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => CameraPhotoPage(
              camera: StillCamera(),
              confirmLabel: strings.choose,
            ),
          ),
        );
      } else {
        final file = await openFile(
          acceptedTypeGroups: [
            XTypeGroup(
              label: strings.photo,
              extensions: ['jpg', 'jpeg', 'png', 'webp'],
              mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
            ),
          ],
        );
        if (file == null || !mounted) return;
        if (await file.length() > maxPhotoSize) {
          throw FormatException(strings.chooseAPhotoUpTo10Mb);
        }
        bytes = await file.readAsBytes();
      }
      if (bytes == null || !mounted) return;
      validatePhoto(bytes);
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) {
          if (math.max(w, h) <= 2048) return const ui.TargetImageSize();
          return w >= h
              ? const ui.TargetImageSize(width: 2048)
              : const ui.TargetImageSize(height: 2048);
        },
      );
      try {
        final image = (await codec.getNextFrame()).image;
        if (mounted) {
          _setPhoto(image);
        } else {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (e) {
      if (mounted) {
        error = e is FormatException ? e.message : strings.couldNotOpenThePhoto;
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save({bool remove = false}) async {
    if (remove) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(strings.removePhoto),
          content: Text(strings.theDefaultIconWillAppearOnAllDevices),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(strings.labelDelete),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes = remove ? null : await _render(photo!, crop!.source);
      if (!mounted) return;
      if (widget.onSave case final callback?) {
        await callback(bytes);
      } else {
        final api = ref.read(avatarApiProvider);
        if (api == null) {
          throw FormatException(strings.connectToTheInternetToChangeYourPhoto);
        }
        await api.change(widget.id, bytes);
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is FormatException
              ? e.message
              : strings.couldNotSaveThePhotoCheckYourConnection;
        });
      }
    }
  }

  Widget preview(double size, AvatarCrop view) {
    Offset anchor(Offset local) => local / size - const Offset(.5, .5);
    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          GestureBinding.instance.pointerSignalResolver.register(event, (_) {
            if (mounted) {
              setState(
                () => view.zoom(
                  view.scale * math.exp(-event.scrollDelta.dy * .0015),
                  anchor(event.localPosition),
                ),
              );
            }
          });
        }
      },
      child: GestureDetector(
        key: const Key('avatar-crop'),
        behavior: HitTestBehavior.opaque,
        onScaleStart: (_) => startScale = view.scale,
        onScaleUpdate: (event) => setState(() {
          view.move(event.focalPointDelta / size);
          view.zoom(startScale * event.scale, anchor(event.localFocalPoint));
        }),
        child: CustomPaint(
          size: Size.square(size),
          painter: _CropPainter(
            photo!,
            view.source,
            Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final existing = ref.watch(avatarProvider(widget.id)).value;
    final view = crop;
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.changePhoto)),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final side = math.min(
              360.0,
              math.min(box.maxWidth - 40, math.max(160.0, box.maxHeight * .47)),
            );
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: IgnorePointer(
                    ignoring: busy,
                    child: Column(
                      children: [
                        if (view != null)
                          preview(side, view)
                        else
                          Avatar(
                            widget.id,
                            size: side,
                            fallback: CircleAvatar(
                              radius: side / 2,
                              child: Icon(
                                widget.id.kind == 'saved'
                                    ? Icons.bookmark_outline
                                    : widget.id.kind == 'group'
                                    ? Icons.groups_outlined
                                    : Icons.person_outline,
                                size: side * .48,
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        if (view != null) ...[
                          Text(
                            context.strings.moveThePhotoInsideTheCircle,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium,
                          ),
                          Row(
                            children: [
                              IconButton(
                                tooltip: context.strings.zoomOut,
                                onPressed: view.scale <= 1
                                    ? null
                                    : () => setState(
                                        () => view.zoom(view.scale - .25),
                                      ),
                                icon: const Icon(Icons.remove),
                              ),
                              Expanded(
                                child: Slider(
                                  value: view.scale,
                                  min: 1,
                                  max: 6,
                                  onChanged: (value) =>
                                      setState(() => view.zoom(value)),
                                ),
                              ),
                              IconButton(
                                tooltip: context.strings.zoomIn,
                                onPressed: view.scale >= 6
                                    ? null
                                    : () => setState(
                                        () => view.zoom(view.scale + .25),
                                      ),
                                icon: const Icon(Icons.add),
                              ),
                            ],
                          ),
                        ],
                        if (busy) const LinearProgressIndicator(),
                        if (error != null)
                          Text(
                            error!,
                            style: TextStyle(color: theme.colorScheme.error),
                            textAlign: TextAlign.center,
                          ),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => choose(false),
                              icon: const Icon(Icons.photo_library_outlined),
                              label: Text(context.strings.choosePhoto),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => choose(true),
                              icon: const Icon(Icons.photo_camera_outlined),
                              label: Text(context.strings.takePhoto),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: view == null || busy ? null : save,
                            icon: const Icon(Icons.check),
                            label: Text(context.strings.save),
                          ),
                        ),
                        if (existing != null)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: theme.colorScheme.error,
                            ),
                            onPressed: () => save(remove: true),
                            icon: const Icon(Icons.delete_outline),
                            label: Text(context.strings.removePhotoDetail),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.photo, this.source, this.rim);
  final ui.Image photo;
  final Rect source;
  final Color rim;
  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    canvas.drawRect(area, Paint()..color = Colors.white);
    canvas.drawImageRect(
      photo,
      source,
      area,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(area)
      ..addOval(area);
    canvas.drawPath(shade, Paint()..color = Colors.black54);
    canvas.drawOval(
      area,
      Paint()
        ..color = rim
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      photo != old.photo || source != old.source || rim != old.rim;
}
