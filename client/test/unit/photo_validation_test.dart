import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/photo_validation.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE7sAAAAASUVORK5CYII=',
  );
  final webp = base64Decode(
    'UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA',
  );
  test('accepts JPEG dimensions after metadata, PNG and WebP', () {
    final jpegHeader = Uint8List.fromList([
      0xff,
      0xd8,
      0xff,
      0xe0,
      0,
      4,
      0,
      0,
      0xff,
      0xc0,
      0,
      17,
      8,
      0x10,
      0xbc,
      0x16,
      0x50,
      3,
      1,
      0x22,
      0,
      2,
      0x11,
      1,
      3,
      0x11,
      1,
      0xff,
      0xd9,
    ]);
    for (final photo in [jpegHeader, png, webp]) {
      expect(() => validatePhoto(photo), returnsNormally);
    }
  });
  test('rejects oversized files, excessive dimensions and invalid formats', () {
    final oversized = Uint8List.fromList(png);
    ByteData.sublistView(oversized)
      ..setUint32(16, 8001)
      ..setUint32(20, 8000);
    for (final photo in [
      Uint8List(maxPhotoSize + 1),
      oversized,
      Uint8List(4),
      base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=='),
    ]) {
      expect(() => validatePhoto(photo), throwsFormatException);
    }
  });
}
