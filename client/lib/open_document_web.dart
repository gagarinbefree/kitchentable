import 'dart:async';
import 'dart:js_interop';

import 'package:file_selector/file_selector.dart';
import 'package:web/web.dart' as web;

import 'chat_file.dart';
import 'photo_storage.dart';

Future<XFile?> selectDocument() => openFile();

Future<void> openDocument(
  PhotoStorage storage,
  String id,
  ChatFile file,
) async {
  final bytes = await storage.read('file-$id');
  if (bytes == null || bytes.length != file.size) {
    throw StateError('File unavailable');
  }
  final blob = web.Blob(
    [bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/octet-stream'),
  );
  final url = web.URL.createObjectURL(blob);
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = file.name;
  try {
    web.document.body!.appendChild(anchor);
    anchor.click();
  } finally {
    anchor.remove();
    Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  }
}
