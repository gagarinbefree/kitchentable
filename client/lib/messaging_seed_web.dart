import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

extension type _Record._(JSObject _) implements JSObject {
  external factory _Record({
    required web.CryptoKey key,
    required JSUint8Array iv,
    required JSArrayBuffer ciphertext,
  });
  external web.CryptoKey get key;
  external JSUint8Array get iv;
  external JSArrayBuffer get ciphertext;
}

const _store = 'identities';

Future<JSAny?> _result(web.IDBRequest request) {
  final done = Completer<JSAny?>();
  request.onsuccess = ((web.Event _) => done.complete(request.result)).toJS;
  request.onerror = ((web.Event _) {
    done.completeError(StateError('Messaging key storage unavailable'));
  }).toJS;
  return done.future;
}

Future<void> _insert(web.IDBDatabase database, String id, _Record record) {
  final done = Completer<void>();
  final tx = database.transaction(_store.toJS, 'readwrite');
  tx.oncomplete = ((web.Event _) => done.complete()).toJS;
  tx.onabort = ((web.Event _) {
    done.completeError(StateError('Messaging key was not saved'));
  }).toJS;
  // Never overwrite an existing identity, even on a conflicting first launch.
  tx.objectStore(_store).add(record, id.toJS);
  return done.future;
}

JSObject _params(String id, JSUint8Array iv) =>
    {
          'name': 'AES-GCM',
          'iv': iv,
          'additionalData': utf8.encode(id).toJS,
        }.jsify()
        as JSObject;

Future<JSUint8Array> _open(String id) async {
  final request = web.window.indexedDB.open(
    'kitchentable-messaging-keys-v1',
    1,
  );
  request.onupgradeneeded = ((web.Event _) {
    (request.result as web.IDBDatabase).createObjectStore(_store);
  }).toJS;
  final database = await _result(request) as web.IDBDatabase;
  try {
    final crypto = web.window.crypto;
    final subtle = crypto.subtle;
    final store = database.transaction(_store.toJS).objectStore(_store);
    var record = await _result(store.get(id.toJS)) as _Record?;
    if (record == null) {
      final key =
          await subtle
                  .generateKey(
                    {'name': 'AES-GCM', 'length': 256}.jsify()!,
                    false,
                    ['encrypt'.toJS, 'decrypt'.toJS].toJS,
                  )
                  .toDart
              as web.CryptoKey;
      final iv = Uint8List(12).toJS;
      final seed = Uint8List(32).toJS;
      crypto.getRandomValues(iv);
      crypto.getRandomValues(seed);
      try {
        final ciphertext = await subtle
            .encrypt(_params(id, iv), key, seed)
            .toDart;
        await _insert(
          database,
          id,
          _Record(key: key, iv: iv, ciphertext: ciphertext as JSArrayBuffer),
        );
      } finally {
        seed.toDart.fillRange(0, 32, 0);
      }
      // Verify the browser preserved the non-extractable CryptoKey on disk.
      final saved = database.transaction(_store.toJS).objectStore(_store);
      record = await _result(saved.get(id.toJS)) as _Record;
    }
    if (record.key.extractable) throw StateError('Invalid wrapping key');
    final clear = await subtle
        .decrypt(_params(id, record.iv), record.key, record.ciphertext)
        .toDart;
    return (clear as JSArrayBuffer).toDart.asUint8List().toJS;
  } finally {
    database.close();
  }
}

Future<Uint8List> loadMessagingSeed(String id) async {
  final bytes = await web.window.navigator.locks
      .request(
        'kitchentable-messaging-keys',
        ((JSAny? _) => _open(id).toJS).toJS,
      )
      .toDart;
  return (bytes as JSUint8Array).toDart;
}
