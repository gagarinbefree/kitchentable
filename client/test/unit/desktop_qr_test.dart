import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/desktop_qr.dart';
import 'package:kitchentable/device_link.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  test('Windows reads the exact linking ticket from a phone QR image', () {
    final ticket = DeviceTicket('a' * 64, Uint8List(32)).code;
    final code = QrImage(
      QrCode.fromData(data: ticket, errorCorrectLevel: QrErrorCorrectLevel.L),
    );
    const scale = 6;
    final size = (code.moduleCount + 8) * scale;
    final pixels = Int32List(size * size)..fillRange(0, size * size, -1);
    expect(decodeDesktopQr((size, size, pixels)), isNull);
    for (var y = 0; y < code.moduleCount; y++) {
      for (var x = 0; x < code.moduleCount; x++) {
        if (!code.isDark(y, x)) continue;
        for (var row = 0; row < scale; row++) {
          final start = ((y + 4) * scale + row) * size + (x + 4) * scale;
          pixels.fillRange(start, start + scale, 0xff000000);
        }
      }
    }
    expect(decodeDesktopQr((size, size, pixels)), ticket);
  });
}
