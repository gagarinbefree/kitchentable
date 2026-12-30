import 'dart:typed_data';

import 'localization.dart';

const maxVoiceSeconds = 60;
const voiceSampleRate = 16000;
const _perSecond = voiceSampleRate * 2;
const maxVoiceBytes = maxVoiceSeconds * _perSecond;

Uint8List _header(int count) {
  final data = ByteData(44);
  data.setUint32(0, 0x52494646); // RIFF
  data.setUint32(4, count + 36, Endian.little);
  data.setUint32(8, 0x57415645); // WAVE
  data.setUint32(12, 0x666d7420); // fmt
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, voiceSampleRate, Endian.little);
  data.setUint32(28, _perSecond, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  data.setUint32(36, 0x64617461); // data
  data.setUint32(40, count, Endian.little);
  return data.buffer.asUint8List();
}

Uint8List voiceWav(Uint8List pcm) {
  if (pcm.length < _perSecond ~/ 10) {
    throw FormatException(strings.recordingTooShortTryAgain);
  }
  final size = pcm.length.clamp(0, maxVoiceBytes).toInt() & ~1;
  return Uint8List(size + 44)
    ..setAll(0, _header(size))
    ..setRange(44, size + 44, pcm);
}

int voiceDuration(Uint8List wav) {
  final invalid = FormatException(
    strings.invalidRecordingMaximumLengthIs1Minute,
  );
  final size = wav.length - 44;
  if (size < _perSecond ~/ 10 || size > maxVoiceBytes || size.isOdd) {
    throw invalid;
  }
  final header = _header(size);
  for (int i = 0; i < header.length; i++) {
    if (wav[i] != header[i]) throw invalid;
  }
  return (size + _perSecond - 1) ~/ _perSecond;
}
