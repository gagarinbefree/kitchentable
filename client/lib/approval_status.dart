import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'profiles.dart';
import 'room_transport.dart';

final currentApprovalProvider = StreamProvider<ContactApproval?>((ref) {
  final owner = ref.watch(directChatProvider.select((s) => s.number));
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
          if (ref.read(profileNamesProvider)[approval.peer] == null) {
            await ref
                .read(profileNamesProvider.notifier)
                .save(approval.peer, name);
          }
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
    ),
    'rejected' => Column(
      children: [
        const Text(
          'Не удалось подтвердить добавление абонента. Обратитесь к администратору.',
        ),
        TextButton(
          onPressed: () async {
            try {
              await const MethodChannel('kitchentable/support')
                  .invokeMethod<void>('email');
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
      'Время подтверждения истекло. Попросите абонента показать новый QR-код.',
    ),
    _ => const SizedBox.shrink(),
  };
}
