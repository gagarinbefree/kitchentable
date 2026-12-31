import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'localization.dart';
import 'message_cipher.dart';
import 'photo_validation.dart';
import 'secure_messages.dart';

const maxLinkCoverSize = 300 * 1024;
// The packet also includes Base64 encoding, metadata and group key envelopes.
const maxLinkPacketSize = 768 * 1024;

typedef TextLink = ({int start, int end, Uri uri});

// Only Tilda's public record IDs are useful for choosing a section cover.
// Other fragments may contain private information such as access tokens.
bool isTildaPage(Uri uri) =>
    const ['.tilda.ws', '.tilda.ru', '.tilda.site'].any(uri.host.endsWith);

Uri previewAddress(Uri uri) =>
    isTildaPage(uri) && RegExp(r'^rec[0-9]{1,20}$').hasMatch(uri.fragment)
    ? uri
    : uri.removeFragment();

final _web = RegExp(
  r'''(?:https?://|www\.)[^\s<>"'\u00ab\u00bb]+''',
  caseSensitive: false,
);

// Bare domains are recognized only for local notes. They must never trigger
// an automatic lookup when a user types in a direct or group conversation.
final _savedWeb = RegExp(
  r'''(?:https?://|www\.|(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\b)[^\s<>"'\u00ab\u00bb]*''',
  caseSensitive: false,
);
final _fileName = RegExp(
  r'\.(?:pdf|txt|docx?|xlsx?|pptx?|jpe?g|png|gif|webp|heic|zip|rar|mp[34]|mov|apk|exe)$',
  caseSensitive: false,
);
final _scheme = RegExp(r'^https?://', caseSensitive: false);
final _noteBoundary = RegExp(r'''[\s(\[{"'\u00ab]''');

bool isExplicitLink(String text, TextLink link) =>
    _web.matchAsPrefix(text, link.start) != null;

Uri? webAddress(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !{'https', 'http'}.contains(uri.scheme) ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      value.contains('\\') ||
      uri.authority.contains('@') ||
      RegExp(r'[\x00-\x20\u202a-\u202e\u2066-\u2069]').hasMatch(value)) {
    return null;
  }
  return uri;
}

Iterable<TextLink> linksIn(String text, {bool saved = false}) sync* {
  final pattern = saved ? _savedWeb : _web;
  for (final m in pattern.allMatches(text)) {
    var url = m[0]!;
    final explicit = _scheme.hasMatch(url);
    if (m.start > 0) {
      final before = text[m.start - 1];
      if (RegExp(r'[\w@]').hasMatch(before)) continue;
      if (saved && !explicit && !_noteBoundary.hasMatch(before)) continue;
    }
    final balance = '('.allMatches(url).length - ')'.allMatches(url).length;
    var extra = -balance;
    while (url.isNotEmpty &&
        ('.!,;:?]}…'.contains(url[url.length - 1]) ||
            (url.endsWith(')') && extra-- > 0))) {
      url = url.substring(0, url.length - 1);
    }
    if (!explicit && !url.contains('.')) continue;
    if (saved &&
        !explicit &&
        !url.toLowerCase().startsWith('www.') &&
        !url.contains('/') &&
        _fileName.hasMatch(url)) {
      continue;
    }
    final uri = webAddress(explicit ? url : 'https://$url');
    if (uri != null) {
      yield (start: m.start, end: m.start + url.length, uri: uri);
    }
  }
}

// The destination always comes from the user's text, never from Open Graph.
class LinkContent {
  LinkContent(
    this.text, {
    this.title = '',
    this.description = '',
    this.image,
    this.preview = true,
    this.saved = false,
  });
  final String text, title, description;
  final Uint8List? image;
  final bool preview;
  final bool saved;
  late final links = List<TextLink>.unmodifiable(linksIn(text, saved: saved));
  Uri get first => links.first.uri;

  factory LinkContent.fromPreview(
    String text,
    Map<String, dynamic> fields, {
    bool saved = false,
  }) {
    String short(String key, int limit) {
      final value = fields[key];
      return value is String && value.length <= limit ? value : '';
    }

    Uint8List? image;
    try {
      final encoded = fields['image'];
      if (encoded is String && encoded.length <= (maxLinkCoverSize ~/ 3) * 4) {
        final bytes = base64Decode(encoded);
        validatePhoto(bytes);
        image = bytes;
      }
    } on FormatException {
      // A broken poster must not prevent opening the original link.
    }
    return LinkContent(
      text,
      title: short('title', 160),
      description: short('description', 300),
      image: image,
      preview: fields['preview'] != false,
      saved: saved,
    );
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'title': title,
    'description': description,
    'preview': preview,
    if (image != null) 'image': base64Encode(image!),
  };
  Uint8List encode() => utf8.encode(jsonEncode(toJson()));
  factory LinkContent.decode(List<int> bytes, {bool saved = false}) {
    final fields = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final text = fields['text'];
    if (text is! String ||
        text.length > 2000 ||
        linksIn(text, saved: saved).isEmpty) {
      throw const FormatException('Invalid link');
    }
    return LinkContent.fromPreview(text, fields, saved: saved);
  }
}

// Wrap a single per-message content key using the existing messaging policy.
// The image is encrypted once regardless of group size.
final _aead = Xchacha20.poly1305Aead();
Future<Map<String, dynamic>> sealLink(
  LinkContent link,
  SecureMessages? secure,
  MessageHeader header,
  Set<int> peers,
) async {
  final bytes = link.encode();
  final key = await _aead.newSecretKey();
  try {
    final wrapped = await secure.forSend(
      header,
      base64Encode(await key.extractBytes()),
      peers,
    );
    final cipher = wrapped['cipher'];
    final data = cipher == null
        ? bytes
        : (await _aead.encrypt(
            bytes,
            secretKey: key,
            nonce: _aead.newNonce(),
          )).concatenation();
    return {
      'audience': peers.toList()..sort(),
      'cipher': ?cipher,
      'data': base64Encode(data),
    };
  } finally {
    key.destroy();
  }
}

Future<LinkContent> openLink(
  Map<String, dynamic> packet,
  SecureMessages? secure,
  MessageHeader header, {
  bool saved = false,
}) async {
  final bytes = base64Decode(packet['data'] as String);
  if (!packet.containsKey('cipher')) {
    return LinkContent.decode(bytes, saved: saved);
  }
  if (secure == null) throw FormatException(strings.missingKey);
  final key = SecretKeyData(
    base64Decode(await secure.display(header, packet)),
    overwriteWhenDestroyed: true,
  );
  try {
    final box = SecretBox.fromConcatenation(
      bytes,
      nonceLength: _aead.nonceLength,
      macLength: _aead.macAlgorithm.macLength,
    );
    return LinkContent.decode(
      await _aead.decrypt(box, secretKey: key),
      saved: saved,
    );
  } finally {
    key.destroy();
  }
}
