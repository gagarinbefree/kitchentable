import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/messaging_keys.dart';
import 'package:kitchentable/messaging_seed_android.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const codec = StandardMethodCodec();
  const name = 'kitchentable/messaging-keys';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final bytes = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final reply = codec.encodeSuccessEnvelope(bytes).asUnmodifiableView();
  var requests = 0;
  setUp(() {
    requests = 0;
    messenger.setMockMessageHandler(name, (data) async {
      final call = codec.decodeMethodCall(data);
      expect(call.method, 'open');
      expect(call.arguments, matches(RegExp(r'^[a-f0-9]{64}$')));
      requests++;
      return reply;
    });
  });
  tearDown(() => messenger.setMockMessageHandler(name, null));

  test(
    'wiping the working seed never writes to Android channel memory',
    () async {
      final platformView = codec.decodeEnvelope(reply) as Uint8List;
      expect(() => platformView.fillRange(0, 32, 0), throwsUnsupportedError);
      final working = await loadMessagingSeed('a' * 64);
      expect(working, bytes);
      working.fillRange(0, working.length, 0);
      expect(working, everyElement(0));
      expect(platformView, bytes);
    },
  );

  test('Android accepts read-only platform replies across key opens', () async {
    final first = await openMessagingKey('device');
    addTearDown(first.destroy);
    final second = await openMessagingKey('device');
    addTearDown(second.destroy);
    expect(requests, 2);
    expect(await first.extractPublicKey(), await second.extractPublicKey());
    expect(codec.decodeEnvelope(reply), bytes);
  });
}
