import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'links.dart' show maxLinkCoverSize;
import 'localization.dart';
import 'photo_validation.dart';

Future<Uint8List?> pickLinkCover() async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: strings.photo,
        extensions: ['jpg', 'jpeg', 'png', 'webp'],
        mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
        uniformTypeIdentifiers: [
          'public.jpeg',
          'public.png',
          'org.webmproject.webp',
        ],
      ),
    ],
  );
  if (file == null) return null;
  if (await file.length() > maxPhotoSize) {
    throw FormatException(strings.chooseAPhotoUpTo10Mb);
  }
  return prepareLinkCover(await file.readAsBytes());
}

// Encode only the scaled pixels so the cover carries no file metadata.
Future<Uint8List> prepareLinkCover(Uint8List bytes) async {
  validatePhoto(bytes);
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (w, h) {
      if (w <= 640 && h <= 640) return const ui.TargetImageSize();
      return w >= h
          ? const ui.TargetImageSize(width: 640)
          : const ui.TargetImageSize(height: 640);
    },
  );
  final (int, int, Uint8List) pixels;
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) {
        throw FormatException(strings.couldNotReadThePhoto);
      }
      pixels = (image.width, image.height, Uint8List.sublistView(rgba));
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
  return compute(_encode, pixels);
}

Uint8List _encode((int, int, Uint8List) pixels) {
  final (width, height, rgba) = pixels;
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
  );
  for (final quality in [85, 65, 45]) {
    final bytes = img.encodeJpg(
      image,
      quality: quality,
      chroma: img.JpegChroma.yuv420,
    );
    if (bytes.length <= maxLinkCoverSize) return bytes;
  }
  throw FormatException(strings.couldNotResizeTheCoverPhoto);
}
