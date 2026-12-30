@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/avatars.dart';
import 'package:kitchentable/photo_storage.dart';
import 'package:web/web.dart' as web;

void main() {
  test('a cached JPEG decodes via the Flutter Web bitmap path', () async {
    final disk = PhotoStorage();
    final key = AvatarId.user(42).cacheKey(7);
    addTearDown(() => disk.remove(key));
    final jpeg = img.encodeJpg(img.Image(width: 256, height: 256));
    await disk.write(key, AvatarData('a' * 32, jpeg).pack());
    final bytes = (await watchAvatar(
      disk,
      key,
      null,
      (_) => throw StateError('offline'),
    ).first)!;
    final blob = web.Blob([bytes.buffer.toJS].toJS);
    final bitmap = await web.window.createImageBitmap(blob).toDart;
    addTearDown(() => bitmap.close());
    expect(bitmap.width, 256);
    expect(bitmap.height, 256);
  });
}
