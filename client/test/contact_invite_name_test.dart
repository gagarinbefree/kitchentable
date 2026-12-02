import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/contact_invite.dart';
import 'package:kitchentable/approval_status.dart';
import 'package:kitchentable/room_transport.dart';
import 'package:kitchentable/profiles.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/device_preferences.dart';
import 'support/direct_fake.dart';

void main() {
  testWidgets('accepting a named QR saves the name on the scanner device', (
    tester,
  ) async {
    final preferences = DevicePreferences();
    final direct = DirectFake();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          directTransportProvider.overrideWithValue(direct),
          profilePreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const ContactInvitePage(),
                  ),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сканировать QR'));
    await tester.pump();
    final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
    scanner.onDetect!(
      BarcodeCapture(
        barcodes: [Barcode(rawValue: contactInviteCode('a' * 64, 'Аня'))],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Ожидайте подтверждения администратора'), findsOneWidget);
    expect(direct.peers, isNot(contains(100002)));
    expect(preferences.values.values, contains('Аня'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('rejected and expired requests show administrator guidance', (
    tester,
  ) async {
    final rejected = ContactApproval('id', 100002, 'rejected', DateTime(2026));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: ApprovalNotice(rejected))),
    );
    expect(find.textContaining('Не удалось подтвердить'), findsOneWidget);
    expect(find.text('gagarinbefree@gmail.com'), findsOneWidget);
    final expired = ContactApproval('id', 100002, 'expired', DateTime(2026));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: ApprovalNotice(expired))),
    );
    expect(find.textContaining('Время подтверждения истекло'), findsOneWidget);
  });

  testWidgets('a named QR can be switched to the older format', (tester) async {
    final direct = DirectFake();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          directTransportProvider.overrideWithValue(direct),
          initialProfileNamesProvider.overrideWithValue({null: 'Мария'}),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const ContactInvitePage(),
                  ),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    var qr = tester.widget<QrImageView>(find.byType(QrImageView));
    expect(qr.backgroundColor, Colors.white);
    await tester.tap(find.text('QR для старой версии'));
    await tester.pumpAndSettle();
    qr = tester.widget<QrImageView>(find.byType(QrImageView));
    expect(find.text('QR с именем'), findsOneWidget);
    await tester.tap(find.text('QR с именем'));
    await tester.pumpAndSettle();
    qr = tester.widget<QrImageView>(find.byType(QrImageView));
    expect(find.text('QR для старой версии'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
