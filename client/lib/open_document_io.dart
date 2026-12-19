import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

import 'chat_file.dart';
import 'photo_storage.dart';

Future<XFile?> selectDocument() async {
  try {
    final data = await const MethodChannel('kitchentable/documents')
        .invokeMapMethod<String, dynamic>('pick');
    if (data == null) return null;
    final bytes = data['bytes'] as Uint8List;
    final name = data['name'] as String;
    ChatFile(name, bytes.length);
    return XFile.fromData(bytes, name: name, path: name);
  } on PlatformException catch (e) {
    if (e.code == 'size') throw const FormatException('Выберите файл до 20 МБ');
    rethrow;
  }
}

Future<void> openDocument(
  PhotoStorage storage,
  String id,
  ChatFile file,
) async {
  await const MethodChannel('kitchentable/documents')
      .invokeMethod<void>('open', {'id': id, 'name': file.name});
}
