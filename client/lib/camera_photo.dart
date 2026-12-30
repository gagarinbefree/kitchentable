import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'photo_validation.dart';
import 'camera_io.dart' if (dart.library.js_interop) 'camera_web.dart';

export 'camera_io.dart'
    if (dart.library.js_interop) 'camera_web.dart'
    show StillCamera;

class CameraPhotoPage extends StatefulWidget {
  const CameraPhotoPage({required this.camera, this.confirmLabel, super.key});
  final String? confirmLabel;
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
                : strings.couldNotOpenTheCameraCheckCameraPermissions,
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
        _error = e is FormatException ? e.message : strings.couldNotTakeAPhoto;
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
          tooltip: context.strings.cancel,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Text(
          photo == null ? context.strings.camera : context.strings.photo,
        ),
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
                            tooltip: context.strings.capture,
                            iconSize: 44,
                            icon: const Icon(Icons.camera_alt_outlined),
                            onPressed: _take,
                          ),
                        ),
                        if (_camera.canSwitch)
                          Positioned(
                            right: 16,
                            child: IconButton(
                              tooltip: context.strings.changeCamera,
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
                            child: Text(context.strings.labelRetry),
                          ),
                        if (photo != null && !_taking) ...[
                          TextButton(
                            onPressed: _open,
                            child: Text(context.strings.retake),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, photo),
                            child: Text(
                              widget.confirmLabel ?? context.strings.send,
                            ),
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
