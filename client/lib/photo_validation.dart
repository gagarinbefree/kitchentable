import 'dart:typed_data';

import 'package:image_size_getter/image_size_getter.dart';

const maxRoundSeconds = 30;
const maxPhotoSize = 10 * 1024 * 1024;

String validatePhoto(Uint8List bytes) {
  if (bytes.length > maxPhotoSize) {
    throw const FormatException('Выберите фото до 10 МБ');
  }

  final SizeResult result;
  const unsupported = FormatException(
    'Выберите фото в формате JPEG, PNG или WebP.',
  );
  try {
    result = ImageSizeGetter.getSizeResult(MemoryInput(bytes));
  } on UnsupportedError {
    throw unsupported;
  } catch (_) {
    throw const FormatException('Не удалось прочитать размеры фотографии.');
  }
  final decoder = result.decoder;
  if (decoder is! JpegDecoder &&
      decoder is! PngDecoder &&
      decoder is! WebpDecoder) {
    throw unsupported;
  }
  final size = result.size;
  // VP8X stores the canvas height minus one in three little-endian bytes.
  // image_size_getter 2.4.1 reads only the low two.
  final height =
      decoder is WebpDecoder &&
          bytes.length >= 30 &&
          String.fromCharCodes(bytes, 12, 16) == 'VP8X'
      ? size.height + (bytes[29] << 16)
      : size.height;
  if (size.width <= 0 || height <= 0) {
    throw const FormatException('Некорректные размеры фотографии.');
  }
  if (size.width > 64000000 ~/ height) {
    throw const FormatException('Слишком большое разрешение фото');
  }
  if (decoder is JpegDecoder) return 'jpg';
  if (decoder is PngDecoder) return 'png';
  return 'webp';
}
