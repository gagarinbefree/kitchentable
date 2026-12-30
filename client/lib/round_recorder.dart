import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'localization.dart';

void validateCapture(Uint8List bytes) {
  // A stopped MediaRecorder can return only the WebM header.
  if (bytes.length < 512) {
    throw FormatException(strings.noVideoFramesRecordAgain);
  }
}

abstract interface class RoundRecorder {
  Future<void> prepare();
  Future<void> start();
  Widget preview();
  Future<Uint8List> stop();
  Future<void> close();
}
