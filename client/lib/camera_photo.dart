import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import 'photo_validation.dart';
import 'round_playback_io.dart'
    if (dart.library.js_interop) 'round_playback_web.dart'
    show discardCapture;

class StillCamera {
  CameraController? _controller;
  List<CameraDescription>? _lenses;

  bool get canSwitch =>
      _lenses!.any((c) => c.lensDirection == CameraLensDirection.front) &&
      _lenses!.any((c) => c.lensDirection == CameraLensDirection.back);

  Future<void> open({required bool front}) async {
    final lenses = _lenses ??= await availableCameras();
    if (lenses.isEmpty) {
      _lenses = null;
      throw const FormatException('Камера не найдена');
    }
    final direction = front
        ? CameraLensDirection.front
        : CameraLensDirection.back;
    final lens = lenses.firstWhere(
      (c) => c.lensDirection == direction,
      orElse: () => lenses.first,
    );
    final controller = CameraController(
      lens,
      ResolutionPreset.veryHigh,
      enableAudio: false,
    );
    _controller = controller;
    await controller.initialize();
  }

  Widget preview() => CameraPreview(_controller!);

  Future<Uint8List> capture() async {
    final file = await _controller!.takePicture();
    try {
      if (await file.length() > maxPhotoSize) {
        throw const FormatException('Снимок больше 10 МБ. Переснимите фото.');
      }
      return await file.readAsBytes();
    } finally {
      await discardCapture(file.path);
    }
  }

  Future<void> close() async {
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }
}

class CameraPhotoPage extends StatefulWidget {
  const CameraPhotoPage({required this.camera, super.key});
  final StillCamera camera;

  @override
  State<CameraPhotoPage> createState() => _CameraPhotoPageState();
}

class _CameraPhotoPageState extends State<CameraPhotoPage>
    with WidgetsBindingObserver {
  late final StillCamera _camera;
  int _revision = 0;
  Uint8List? _shot;
  String? _error;
  bool _front = false, _ready = false, _suspended = false, _taking = false;
  Future<void> _work = Future.value();

  @override
  void initState() {
    super.initState();
    _camera = widget.camera;
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  // Serialize closing and reopening the same physical camera on resume or flip.
  Future<void> _release() async {
    try {
      await _camera.close();
    } catch (_) {
      // The OS may already have taken the camera away.
    }
  }

  void _open() {
    final revision = ++_revision;
    setState(() {
      _ready = false;
      _shot = null;
      _error = null;
    });
    _work = _work.then((_) async {
      await _release();
      if (!mounted || _suspended || revision != _revision) return;
      try {
        await _camera.open(front: _front);
        if (mounted && !_suspended && revision == _revision) {
          setState(() => _ready = true);
        }
      } catch (e) {
        await _release();
        if (mounted && !_suspended && revision == _revision) {
          setState(
            () => _error = e is FormatException
                ? e.message
                : 'Не удалось открыть камеру. Проверьте доступ к камере.',
          );
        }
      }
    });
  }

  void _take() {
    if (!_ready || _taking) return;
    setState(() {
      _ready = false;
      _taking = true;
    });
    _work = _work.then((_) async {
      try {
        final bytes = await _camera.capture();
        validatePhoto(bytes);
        _shot = bytes;
      } catch (e) {
        _error = e is FormatException
            ? e.message
            : 'Не удалось сделать снимок.';
      } finally {
        await _release();
        if (mounted) setState(() => _taking = false);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_shot != null || _taking || _error != null) return;
    if (state == AppLifecycleState.resumed && _suspended) {
      _suspended = false;
      _open();
    } else if (!_suspended &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            (state == AppLifecycleState.inactive && _ready))) {
      setState(() {
        _suspended = true;
        _ready = false;
      });
      _work = _work.then((_) => _release());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_work.then((_) => _release()));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final photo = _shot;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Отмена',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Text(photo == null ? 'Камера' : 'Фото'),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_error!, textAlign: TextAlign.center),
                      )
                    : photo != null
                    ? Image.memory(photo, fit: BoxFit.contain, cacheWidth: 1200)
                    : _suspended
                    ? const SizedBox.shrink()
                    : _ready || _taking
                    ? _camera.preview()
                    : const CircularProgressIndicator(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: _ready
                  ? Stack(
                      alignment: Alignment.center,
                      children: [
                        Center(
                          child: IconButton.filled(
                            tooltip: 'Снять',
                            iconSize: 44,
                            icon: const Icon(Icons.camera_alt_outlined),
                            onPressed: _take,
                          ),
                        ),
                        if (_camera.canSwitch)
                          Positioned(
                            right: 16,
                            child: IconButton(
                              tooltip: 'Сменить камеру',
                              icon: const Icon(Icons.cameraswitch_outlined),
                              onPressed: () {
                                _front = !_front;
                                _open();
                              },
                            ),
                          ),
                      ],
                    )
                  : Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      children: [
                        if (_error != null)
                          TextButton(
                            onPressed: _open,
                            child: const Text('Повторить'),
                          ),
                        if (photo != null && !_taking) ...[
                          TextButton(
                            onPressed: _open,
                            child: const Text('Переснять'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, photo),
                            child: const Text('Отправить'),
                          ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
