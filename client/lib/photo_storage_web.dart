import 'dart:typed_data';

import 'package:idb_shim/idb_browser.dart';

class PhotoStorage {
  late final _database = idbFactoryNative.open(
    'kitchentable-chat-photos',
    version: 1,
    onUpgradeNeeded: (event) => event.database.createObjectStore('files'),
  );
  Future<Uint8List?> read(String key) async {
    final tx = (await _database).transaction('files', idbModeReadOnly);
    return await tx.objectStore('files').getObject(key) as Uint8List?;
  }

  Future<void> write(String key, Uint8List bytes) async {
    final tx = (await _database).transaction('files', idbModeReadWrite);
    await tx.objectStore('files').put(bytes, key);
    await tx.completed;
  }

  Future<void> remove(String key) async {
    final tx = (await _database).transaction('files', idbModeReadWrite);
    await tx.objectStore('files').delete(key);
    await tx.completed;
  }

  Future<List<String>> keys() async {
    final tx = (await _database).transaction('files', idbModeReadOnly);
    return (await tx.objectStore('files').getAllKeys()).cast<String>();
  }
}
