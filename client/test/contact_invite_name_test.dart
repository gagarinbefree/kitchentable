import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat.dart';
import 'package:kitchentable/contact_invite.dart';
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
    await tester.pumpAndSettle();
    expect(find.text('Добавить абонента Аня (100002)?'), findsOneWidget);
    await tester.tap(find.text('Добавить в контакты'));
    await tester.pumpAndSettle();
    expect(preferences.values['100002'], 'Аня');
    expect(direct.peers, contains(100002));
    await tester.pumpWidget(const SizedBox.shrink());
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
