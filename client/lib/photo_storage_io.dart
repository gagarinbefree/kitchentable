import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

class PhotoStorage {
  Future<Directory> _root() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/chat-photos')
          .create(recursive: true);
  Future<File> _file(String key) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(key)) {
      throw const FormatException('Invalid photo key');
    }
    return File('${(await _root()).path}/$key');
  }

  Future<Uint8List?> read(String key) async {
    final file = await _file(key);
    return await file.exists() ? file.readAsBytes() : null;
  }

  Future<void> write(String key, Uint8List bytes) async {
    final file = await _file(key);
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  }

  Future<void> remove(String key) async {
    final file = await _file(key);
    if (await file.exists()) await file.delete();
  }

  Future<List<String>> keys() async => (await (await _root()).list().toList())
      .whereType<File>()
      .map((e) => e.uri.pathSegments.last)
      .where((k) => !k.endsWith('.tmp'))
      .toList();
}
