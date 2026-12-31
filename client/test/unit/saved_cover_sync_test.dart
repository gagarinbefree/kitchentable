import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' show X25519;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/links.dart';
import 'package:kitchentable/message_cipher.dart';
import 'package:kitchentable/offline.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/saved_covers.dart';
import 'package:kitchentable/saved_notes.dart';
import 'package:kitchentable/secure_messages.dart';

import '../photo_transfer_test.dart' show MemoryPhotos;

void main() {
  const note = '12345678-1234-4234-8234-123456789abc';
  const key = (owner: 12, id: note, revision: 0);
  const url = 'https://habr.com/ru/articles/1127206/';
  const rows = [
    {'id': note, 'text': url, 'revision': 0},
  ];
  final image = img.encodePng(img.Image(width: 20, height: 30));
  final card = LinkContent(url, title: 'Habr', image: image, saved: true);
  late SavedCovers windows, android;
  setUp(() async {
    final pair = await X25519().newKeyPair();
    Future<SavedCovers> device(String name) async => SavedCovers(
      await OfflineStore.open(MemoryPhotos(), name),
      () async => SecureMessages(MessageCipher(12, pair), (_) async => null),
    );
    windows = await device('windows');
    android = await device('android');
    await windows.cache.writeNoteCard(12, note, {
      ...card.toJson(),
      'revision': 0,
    });
  });

  test(
    'saved covers are private and bound to the exact note revision',
    () async {
      expect(savedCoverId(key), '1e3f043c-9f31-757e-b27f-3eb78ebd9312');
      final bytes = await windows.seal(key, card);
      expect(utf8.decode(bytes), isNot(contains(url)));
      expect(jsonDecode(utf8.decode(bytes))['audience'], isEmpty);
      expect((await android.open(key, bytes)).image, image);
      await expectLater(
        android.open((owner: 12, id: note, revision: 1), bytes),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        android.open((owner: 13, id: note, revision: 0), bytes),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        android.open(
          key,
          utf8.encode(
            jsonEncode({'audience': [], 'data': base64Encode(card.encode())}),
          ),
        ),
        throwsFormatException,
      );
      final bare = LinkContent(
        'habr.com/ru/articles/1127206/',
        saved: true,
        image: image,
      );
      expect(
        (await android.open(
          key,
          await windows.seal(key, bare),
        )).first.toString(),
        url,
      );
    },
  );

  test('a late delivery cannot overwrite the edited cover', () async {
    final newer = img.encodePng(img.Image(width: 17, height: 23));
    await android.cache.writeNoteCard(12, note, {
      ...card.toJson(),
      'revision': 1,
      'image': base64Encode(newer),
    });
    await android.restore(key, await windows.seal(key, card));
    final current = await android.cache.readNoteCard(12, note);
    expect(current?['revision'], 1);
    expect(current?['image'], base64Encode(newer));
  });

  test('existing Windows cover retries unchanged and updates an open Android note before ACK', () async {
    final id = savedCoverId(key);
    final uploads = <Uint8List>[];
    final sender = PhotoSync(
      () async => {},
      () => const Stream.empty(),
      12,
      windows.cache.disk,
      (_) {},
      covers: windows,
      client: MockClient((request) async {
        expect(request.url.path, endsWith('/$id/cover'));
        expect(request.url.queryParameters, {'note': note, 'revision': '0'});
        uploads.add(request.bodyBytes);
        return http.Response('', uploads.length == 1 ? 503 : 204);
      }),
    );
    addTearDown(sender.dispose);
    await sender.offerSavedCards([
      {'id': note, 'text': url, 'revision': 1},
    ]);
    expect(uploads, isEmpty);
    await sender.offerSavedCards(rows);
    expect(sender.errors, contains(id));
    await sender.run();
    await sender.offerSavedCards(rows);
    expect(uploads, hasLength(2));
    expect(uploads.last, uploads.first);
    expect(sender.errors, isEmpty);

    final packet = uploads.last;
    final ack = Completer<void>();
    late ProviderContainer container;
    final receiver = PhotoSync(
      () async => {},
      () => Stream.value({
        id: {
          'savedNote': note,
          'revision': 0,
          'sender': 12,
          'peer': 12,
          'group': '',
          'link': true,
          'size': packet.length,
          'sha256': sha256.convert(packet).toString(),
        },
      }),
      12,
      android.cache.disk,
      (arrival) => container.invalidate(savedCoverArrivalProvider(arrival)),
      covers: android,
      client: MockClient((request) async {
        if (request.method == 'GET') return http.Response.bytes(packet, 200);
        expect(request.url.path, endsWith('/$id/read'));
        expect(await android.cache.disk.read('link-$id'), packet);
        expect(
          (await android.cache.readNoteCard(12, note))?['image'],
          base64Encode(image),
        );
        ack.complete();
        return http.Response('', 204);
      }),
    );
    addTearDown(receiver.dispose);
    container = ProviderContainer(
      overrides: [
        offlineProvider.overrideWithValue(android.cache),
        photoSyncProvider.overrideWithValue(receiver),
      ],
    );
    addTearDown(container.dispose);
    final provider = savedCardProvider(key);
    container.listen(provider, (_, _) {});
    expect(await container.read(provider.future), isNull);
    receiver.start();
    await ack.future.timeout(const Duration(seconds: 5));
    expect((await container.read(provider.future))?.image, image);
    // QR history only copies the encrypted attachment to a new device.
    await android.cache.writeNoteCard(12, note, null);
    container.invalidate(provider);
    expect((await container.read(provider.future))?.image, image);
    await receiver.offerSavedCards(rows);
    expect(receiver.errors, isEmpty);
  });
}
