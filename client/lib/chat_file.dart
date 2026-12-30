import 'dart:convert';

import 'localization.dart';

const maxDocumentSize = 20 * 1024 * 1024;

class ChatFile {
  ChatFile(this.name, this.size) {
    if (size <= 0 || size > maxDocumentSize) {
      throw FormatException(strings.chooseANonEmptyFileUpTo20);
    }
    if (name.trim().isEmpty ||
        name.trim() != name ||
        name.endsWith('.') ||
        utf8.encode(name).length > 255 ||
        RegExp(
          r'[/\\:*?"<>|\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]',
        ).hasMatch(name)) {
      throw FormatException(strings.renameTheFileAndTryAgain);
    }
  }

  final String name;
  final int size;
  String get sizeLabel {
    if (size < 1024) return strings.bytes(size);
    final mb = size >= 1024 * 1024;
    final value = size / (mb ? 1024 * 1024 : 1024);
    final number = value
        .toStringAsFixed(1)
        .replaceFirst(RegExp(r'\.0$'), '')
        .replaceFirst('.', ',');
    final unit = mb ? strings.mb : strings.kb;
    return '$number $unit';
  }

  static ChatFile? parse(Map<String, dynamic> data) => data['fileName'] == null
      ? null
      : ChatFile(data['fileName'] as String, data['fileSize'] as int);
}
