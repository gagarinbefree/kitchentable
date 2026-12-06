import 'package:material_ui/material_ui.dart';

class WebNotificationSettings extends StatefulWidget {
  const WebNotificationSettings({
    super.key,
    required this.configured,
    required this.permission,
    required this.subscribe,
    required this.current,
    required this.save,
    required this.disable,
  });
  final bool configured;
  final String Function() permission;
  final Future<void> Function() subscribe, disable;
  final Future<String> Function() current;
  final Future<void> Function(String subscription) save;
  @override
  State<WebNotificationSettings> createState() =>
      _WebNotificationSettingsState();
}

class _WebNotificationSettingsState extends State<WebNotificationSettings> {
  String status = 'loading';
  String? error;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    var next = widget.permission();
    if (next == 'granted') {
      try {
        final endpoint = await widget.current();
        if (endpoint.isEmpty) {
          next = 'default';
        } else {
          try {
            await widget.save(endpoint);
          } catch (_) {
            next = 'unsynced';
          }
        }
      } catch (_) {
        next = 'retry';
      }
    }
    if (mounted) setState(() => status = next);
  }

  Future<void> _toggle() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (status == 'granted') {
        await widget.disable();
      } else if (status != 'unsynced') {
        // Start the OS prompt in the tap handler, even before Firebase sign-in.
        await widget.subscribe();
      }
      await _refresh();
    } catch (_) {
      if (mounted) {
        setState(() {
          status = widget.permission();
          if (status == 'granted') status = 'retry';
          if (status == 'retry' || status == 'default') {
            error =
                'Не удалось подключить уведомления. Нажмите, чтобы повторить.';
          }
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final available =
        ['default', 'granted', 'retry', 'unsynced'].contains(status) &&
        widget.configured;
    final label = switch (status) {
      'install' => 'В Safari выберите «Поделиться» → «На экран Домой» и откройте KitchenTable с иконки.',
      'denied' =>
        'Разрешите уведомления в Настройки → Уведомления → KitchenTable.',
      'unsupported' =>
        'На iPhone требуется iOS 16.4 или новее и запуск с экрана «Домой».',
      'granted' => 'Уведомления включены. Нажмите, чтобы выключить.',
      'unsynced' => 'Разрешение получено. Для доставки уведомлений дождитесь подключения KitchenTable и нажмите здесь ещё раз.',
      'loading' => 'Проверяем разрешение…',
      _ =>
        !widget.configured
            ? 'Уведомления недоступны в этой сборке.'
            : 'Включить уведомления о сообщениях и звонках',
    };
    return ListTile(
      leading: const Icon(Icons.notifications_active_outlined),
      title: const Text('Сообщения и звонки'),
      subtitle: Text(error ?? label),
      trailing: busy
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(),
            )
          : null,
      onTap: available && !busy ? _toggle : null,
    );
  }
}
