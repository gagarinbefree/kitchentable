import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'device_services.dart' show emailSupport;
import 'profiles.dart';
import 'room_transport.dart';

final currentApprovalProvider = StreamProvider<ContactApproval?>((ref) {
  final owner = ref.watch(
    directChatProvider.select(
      (s) => s.connection == Connection.online ? s.number : null,
    ),
  );
  if (owner == null) return Stream.value(null);
  final transport = ref.watch(directTransportProvider);
  final prefs = ref.watch(profilePreferencesProvider);
  return Stream.multi((events) {
    Timer? expiry;
    final stream = transport.watchApproval(owner).asyncMap((approval) async {
      if (approval?.status == 'approved') {
        final key = 'approvalName.${approval!.id}';
        final name = await prefs.getString(key);
        if (name != null && ref.mounted) {
          await ref
              .read(qrNamesProvider.notifier)
              .remember(approval.peer, name);
          await prefs.remove(key);
        }
      }
      return approval;
    });
    final subscription = stream.listen((a) {
      expiry?.cancel();
      if (a?.status == 'pending') {
        final remaining = a!.expiresAt.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          events.add(a.expired);
          return;
        }
        expiry = Timer(remaining, () => events.add(a.expired));
      }
      events.add(a);
    }, onError: events.addError);
    events.onCancel = () {
      expiry?.cancel();
      return subscription.cancel();
    };
  });
});

class ApprovalNotice extends StatelessWidget {
  const ApprovalNotice(this.approval, {super.key});
  final ContactApproval approval;
  @override
  Widget build(BuildContext context) => switch (approval.status) {
    'pending' => const ListTile(
      leading: SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(),
      ),
      title: Text('Ожидайте подтверждения администратора'),
      subtitle: Text('Заявка действует 24 часа.'),
    ),
    'rejected' => Column(
      children: [
        const Text(
          'Не удалось подтвердить добавление абонента. Обратитесь к администратору.',
        ),
        TextButton(
          onPressed: () async {
            try {
              await emailSupport();
            } on PlatformException {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Адрес администратора: gagarinbefree@gmail.com',
                    ),
                  ),
                );
              }
            }
          },
          child: const Text('gagarinbefree@gmail.com'),
        ),
      ],
    ),
    'expired' => const Text(
      'Время подтверждения истекло. Отправьте заявку заново.',
    ),
    _ => const SizedBox.shrink(),
  };
}
