@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat_file.dart';
import 'package:kitchentable/open_document_web.dart';
import 'package:web/web.dart' as web;

import 'photo_transfer_test.dart' show MemoryPhotos;

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE7sAAAAASUVORK5CYII=',
  );

  test('iOS share sheet receives original files and cancellation does not download', () async {
    final navigator = web.window.navigator;
    final shared = <web.File>[];
    final downloads = <String>[];
    final clicks = web.document.body!.onClick.listen((event) {
      final anchor = event.target as web.HTMLAnchorElement;
      event.preventDefault();
      downloads.add(anchor.download);
    });
    final oldTarget = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = oldTarget;
      navigator.delete('share'.toJS);
      navigator.delete('canShare'.toJS);
      clicks.cancel();
    });
    var cancel = false;
    navigator.setProperty('canShare'.toJS, ((web.ShareData data) => true).toJS);
    navigator.setProperty(
      'share'.toJS,
      ((web.ShareData data) {
        shared.add(data.files.toDart.single);
        if (cancel) throw web.DOMException('cancelled', 'AbortError');
        return Future<JSAny?>.value(null).toJS;
      }).toJS,
    );

    expect(await savePhoto('id', png), isNull);
    expect(shared.single.type, 'image/png');
    expect(shared.single.name, endsWith('.png'));
    expect(
      (await shared.single.arrayBuffer().toDart).toDart.asUint8List(),
      png,
    );
    final disk = MemoryPhotos();
    await disk.write('file-id', utf8.encode('тест'));
    final doc = ChatFile('Пример.txt', 8);
    expect(await saveDocument(disk, 'id', doc), isNull);
    expect(shared.last.name, doc.name);
    expect((await shared.last.text().toDart).toDart, 'тест');
    cancel = true;
    expect(await savePhoto('id', png), isNull);
    expect(downloads, isEmpty);
    navigator.setProperty(
      'canShare'.toJS,
      ((web.ShareData data) => false).toJS,
    );
    expect(await saveDocument(disk, 'id', doc), 'Загрузка начата');
    expect(downloads, [doc.name]);
  });
}
