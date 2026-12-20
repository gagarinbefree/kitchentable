import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

import 'chat_file.dart';
import 'photo_storage.dart';
import 'photo_validation.dart';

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

Future<String?> _export(
  String method,
  Map<String, String> args,
  String message,
) async {
  try {
    final saved = await const MethodChannel('kitchentable/documents')
        .invokeMethod<bool>(method, args);
    return saved == true ? message : null;
  } on PlatformException catch (error) {
    if (error.code == 'permission') {
      throw const FormatException(
        'Разрешите сохранение файлов в настройках приложения',
      );
    }
    rethrow;
  }
}

Future<String?> saveDocument(PhotoStorage storage, String id, ChatFile file) =>
    _export('saveDocument', {
      'id': id,
      'name': file.name,
    }, 'Файл сохранён в Downloads');

Future<String?> savePhoto(String id, Uint8List bytes) => _export('savePhoto', {
  'id': id,
  'extension': validatePhoto(bytes),
}, 'Фото сохранено в галерею');
