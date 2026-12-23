import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/device_link.dart';
import 'package:kitchentable/contact_invite.dart';
import 'package:kitchentable/messaging_keys.dart';

void main() {
  final id = 'a' * 64;
  final key = Uint8List.fromList(List.generate(32, (i) => i));
  final seed = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final ticket = DeviceTicket(id, key);

  test('contact QR and device QR are distinct', () {
    expect(parseContactInvite(ticket.code), isNull);
    expect(DeviceTicket.parse(contactInviteCode(id, 'Я')), isNull);
    expect(DeviceTicket.parse(ticket.code)?.id, id);
    expect(DeviceTicket.parse('${ticket.code}/extra'), isNull);
    expect(DeviceTicket.parse('kitchentable://device/$id/abc'), isNull);
  });

  test('exporting a public key leaves the transfer seed intact', () async {
    final expected = Uint8List.fromList(seed);
    await publicMessagingKey(seed);
    expect(seed, expected);
  });
  test(
    'transfer preserves the account key and names and is bound to the request',
    () async {
      final packet = await ticket.seal(123456, seed, {
        null: 'Ирина',
        123: 'Друг',
      });
      expect(packet, isNot(contains(base64Encode(seed))));
      final linked = await DeviceTicket.parse(ticket.code)!
          .open(123456, packet);
      expect(linked.seed, seed);
      expect(linked.names, {null: 'Ирина', 123: 'Друг'});
      expect(
        await publicMessagingKey(linked.seed),
        await publicMessagingKey(seed),
      );
      await expectLater(ticket.open(123457, packet), throwsA(anything));
      await expectLater(
        DeviceTicket('b' * 64, key).open(123456, packet),
        throwsA(anything),
      );
      await expectLater(
        DeviceTicket(id, seed).open(123456, packet),
        throwsA(anything),
      );
    },
  );
  test(
    'wrapped seed can only be opened by the receiving installation',
    () async {
      final box = await wrapAccountSeed(seed, key);
      expect(await unwrapAccountSeed(box, key), seed);
      await expectLater(unwrapAccountSeed(box, seed), throwsA(anything));
    },
  );
}
