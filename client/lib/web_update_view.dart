import 'package:material_ui/material_ui.dart';

import 'activity_bar.dart';

class WebUpdateView extends StatefulWidget {
  const WebUpdateView({
    required this.installed,
    required this.checkVersion,
    required this.apply,
    this.available,
    super.key,
  });
  final String installed;
  final Future<String?> Function() checkVersion;
  final VoidCallback apply;
  final String? available;
  @override
  State<WebUpdateView> createState() => _WebUpdateViewState();
}

class _WebUpdateViewState extends State<WebUpdateView> {
  late Future<String?> check = widget.available != null
      ? Future.value(widget.available)
      : widget.checkVersion();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Обновления')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('Установлена версия ${widget.installed}'),
              const SizedBox(height: 16),
              FutureBuilder<String?>(
                future: check,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const ActivityBar();
                  }
                  if (snapshot.hasError) {
                    return Column(
                      children: [
                        const Text(
                          'Не удалось проверить обновление. Проверьте соединение.',
                        ),
                        OutlinedButton(
                          onPressed: () =>
                              setState(() => check = widget.checkVersion()),
                          child: const Text('Повторить'),
                        ),
                      ],
                    );
                  }
                  if (snapshot.data == null) {
                    return const Text('У вас последняя версия.');
                  }
                  return Column(
                    children: [
                      Text('Доступна версия ${snapshot.data}'),
                      FilledButton(
                        onPressed: widget.apply,
                        child: const Text('Обновить'),
                      ),
                    ],
                  );
                },
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Отмена'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
