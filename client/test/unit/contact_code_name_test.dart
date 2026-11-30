import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/contact_invite.dart';

void main() {
  final token = 'a' * 64;

  test('round trips a Cyrillic name with spaces and symbols', () {
    final code = contactInviteCode(token, '  Аня & Саша 💬  ');
    final invite = parseContactInvite(code);
    expect(invite?.token, token);
    expect(invite?.name, 'Аня & Саша 💬');
  });

  test('accepts existing invitations without a name', () {
    final invite = parseContactInvite('kitchentable://contact/$token');
    expect(invite?.token, token);
    expect(invite?.name, isNull);
  });

  test('rejects duplicate names and unrelated parameters', () {
    expect(
      parseContactInvite('kitchentable://contact/$token?name=A&name=B'),
      isNull,
    );
    expect(
      parseContactInvite('kitchentable://contact/$token?peer=100001'),
      isNull,
    );
  });
}
