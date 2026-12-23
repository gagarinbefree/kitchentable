import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

final _box = Xchacha20.poly1305Aead();

Future<String> _seal(List<int> clear, Uint8List key, String purpose) async {
  final box = await _box.encrypt(
    clear,
    secretKey: SecretKey(key),
    aad: utf8.encode(purpose),
  );
  return base64Encode(box.concatenation());
}

Future<Uint8List> _open(String packet, Uint8List key, String purpose) async {
  final box = SecretBox.fromConcatenation(
    base64Decode(packet),
    nonceLength: 24,
    macLength: 16,
  );
  return Uint8List.fromList(
    await _box.decrypt(
      box,
      secretKey: SecretKey(key),
      aad: utf8.encode(purpose),
    ),
  );
}

Future<String> wrapAccountSeed(Uint8List seed, Uint8List key) =>
    _seal(seed, key, 'KitchenTable/local-account/v1');
Future<Uint8List> unwrapAccountSeed(String box, Uint8List key) =>
    _open(box, key, 'KitchenTable/local-account/v1');

class DeviceTicket {
  DeviceTicket(this.id, this._secret);
  final String id;
  final Uint8List _secret;
  String get code => 'kitchentable://device/$id/${base64Url.encode(_secret)}';

  static DeviceTicket? parse(String? code) {
    if (code == null || code.length > 160) return null;
    final match = RegExp(
      r'^kitchentable://device/([0-9a-f]{64})/([A-Za-z0-9_-]{43}=)$',
    ).firstMatch(code);
    if (match == null) return null;
    try {
      final result = DeviceTicket(match[1]!, base64Url.decode(match[2]!));
      return result.code == code ? result : null;
    } on FormatException {
      return null;
    }
  }

  String _purpose(int number) => 'KitchenTable/link/v1/$id/$number';
  Future<String> seal(
    int number,
    Uint8List seed,
    Map<int?, String> names,
  ) async {
    final metadata = utf8.encode(
      jsonEncode({
        for (final e in names.entries) e.key?.toString() ?? 'self': e.value,
      }),
    );
    if (metadata.length > 49000) throw const FormatException('Too many names');
    final bytes = Uint8List.fromList([...seed, ...metadata]);
    try {
      return await _seal(bytes, _secret, _purpose(number));
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<({Uint8List seed, Map<int?, String> names})> open(
    int number,
    String packet,
  ) async {
    final bytes = await _open(packet, _secret, _purpose(number));
    try {
      final names =
          jsonDecode(utf8.decode(bytes.sublist(32))) as Map<String, dynamic>;
      return (
        seed: bytes.sublist(0, 32),
        names: <int?, String>{
          for (final e in names.entries)
            e.key == 'self' ? null : int.parse(e.key): e.value as String,
        },
      );
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }
}
