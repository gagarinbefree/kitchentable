import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:web/web.dart' as web;

import 'localization.dart';
import 'chat_file.dart';
import 'photo_storage.dart';
import 'photo_validation.dart';

Future<XFile?> selectDocument() => openFile();

Future<void> openDocument(
  PhotoStorage storage,
  String id,
  ChatFile file,
) async {
  await saveDocument(storage, id, file);
}

Future<String?> saveDocument(
  PhotoStorage storage,
  String id,
  ChatFile file,
) async {
  final bytes = await storage.read('file-$id');
  if (bytes == null || bytes.length != file.size) {
    throw StateError('File unavailable');
  }
  return _save(bytes, file.name, 'application/octet-stream');
}

Future<String?> savePhoto(String id, Uint8List bytes) {
  final extension = validatePhoto(bytes);
  final mime = extension == 'jpg' ? 'image/jpeg' : 'image/$extension';
  return _save(
    bytes,
    'IMG_${DateTime.now().millisecondsSinceEpoch}.$extension',
    mime,
  );
}

Future<String?> _save(Uint8List bytes, String name, String mime) async {
  final file = web.File(
    [bytes.toJS].toJS,
    name,
    web.FilePropertyBag(type: mime),
  );
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    final data = web.ShareData(files: [file].toJS);
    final navigator = web.window.navigator;
    try {
      if (navigator.canShare(data)) {
        await navigator.share(data).toDart;
        return null;
      }
    } catch (error) {
      // Cancelling the system sheet must never trigger a second download.
      if ((error as JSAny).isA<web.DOMException>() &&
          (error as web.DOMException).name == 'AbortError') {
        return null;
      }
      // Some browser/file combinations only support ordinary downloads.
    }
  }
  final url = web.URL.createObjectURL(file);
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = name;
  try {
    web.document.body!.appendChild(anchor);
    anchor.click();
    return strings.downloadStarted;
  } finally {
    anchor.remove();
    Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  }
}
