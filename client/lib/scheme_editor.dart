import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'message_bubble.dart';
import 'room_transport.dart';
import 'spectrum_theme.dart';

class SchemeEditor extends ConsumerStatefulWidget {
  const SchemeEditor({super.key, this.existing});
  final UserScheme? existing;
  @override
  ConsumerState<SchemeEditor> createState() => _SchemeEditorState();
}

class _SchemeEditorState extends ConsumerState<SchemeEditor> {
  late final TextEditingController name;
  late Map<SchemeRole, Color> colors;
  late SchemeFont font;
  final random = Random();
  SchemeRole role = SchemeRole.background;
  String? nameError;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    final a = ref.read(appearanceProvider);
    final source = widget.existing ?? a.current;
    colors = source?.colors ?? presetColors(a.isLight);
    font = source?.font ?? SchemeFont.zxSpectrum;
    name = TextEditingController(text: widget.existing?.name ?? '');
  }

  @override
  void dispose() {
    nameFocus.dispose();
    name.dispose();
    super.dispose();
  }

  Future<void> persist(Future<void> Function() write) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await write();
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось сохранить оформление')),
        );
      }
    }
  }

  Future<void> save() async {
    final title = name.text.trim();
    const otherNames = ['Светлая', 'Чёрная'];
    final error = title.isEmpty
        ? 'Введите название'
        : otherNames.any((n) => n.toLowerCase() == title.toLowerCase())
        ? 'Такое название уже есть'
        : null;
    if (error != null) {
      setState(() => nameError = error);
      nameFocus.requestFocus();
      return;
    }
    await persist(
      () => ref
          .read(appearanceProvider.notifier)
          .save(UserScheme(title, colors, font: font)),
    );
  }

  final nameFocus = FocusNode();

  Future<void> remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Удалить схему?'),
        content: Text(widget.existing!.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await persist(() => ref.read(appearanceProvider.notifier).remove());
    }
  }

  @override
  Widget build(BuildContext context) {
    final draft = UserScheme(name.text, colors, font: font);
    final theme = customTheme(draft);
    void selectRole(SchemeRole next) => setState(() => role = next);
    return Scaffold(
      appBar: AppBar(title: const Text('Редактор схемы')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: name,
                    focusNode: nameFocus,
                    maxLength: 40,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: 'Название схемы',
                      errorText: nameError,
                      counterText: '',
                    ),
                    onChanged: (_) {
                      if (nameError != null) setState(() => nameError = null);
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<SchemeFont>(
                    key: ValueKey(font),
                    initialValue: font,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Шрифт'),
                    items: [
                      for (final option in SchemeFont.values)
                        DropdownMenuItem(
                          value: option,
                          child: Text(
                            option.family,
                            style: TextStyle(fontFamily: option.family),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (next) {
                            if (next != null) setState(() => font = next);
                          },
                  ),
                  const SizedBox(height: 12),
                  Theme(
                    data: theme,
                    child: _Preview(select: selectRole),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            colors = randomPalette(random);
                            final choices = SchemeFont.values.toList()
                              ..remove(font);
                            font = choices[random.nextInt(choices.length)];
                          }),
                    icon: const Icon(Icons.casino_outlined),
                    label: const Text('Случайная схема'),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<SchemeRole>(
                    key: ValueKey(role),
                    initialValue: role,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Элемент'),
                    items: [
                      for (final r in SchemeRole.values)
                        DropdownMenuItem(value: r, child: Text(r.label)),
                    ],
                    onChanged: (r) {
                      if (r != null) selectRole(r);
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    children: [
                      for (final entry in zxColors.entries)
                        Semantics(
                          selected: colors[role] == entry.key,
                          child: IconButton(
                            tooltip: entry.value,
                            onPressed: () => setState(
                              () => colors = {...colors, role: entry.key},
                            ),
                            icon: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: entry.key,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Theme.of(context).colorScheme.outline,
                                ),
                              ),
                              child: colors[role] == entry.key
                                  ? Icon(
                                      Icons.check,
                                      color: readableInk(entry.key),
                                      size: 20,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: busy ? null : save,
                    child: const Text('Сохранить и применить'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => Navigator.pop(context),
                    child: const Text('Отмена'),
                  ),
                  if (widget.existing != null)
                    TextButton(
                      onPressed: busy ? null : remove,
                      child: const Text('Удалить схему'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.select});
  final ValueChanged<SchemeRole> select;
  Widget target(SchemeRole role, Widget child) => Semantics(
    button: true,
    label: role.label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => select(role),
      child: IgnorePointer(child: child),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: target(
                    SchemeRole.background,
                    Text('Предпросмотр', style: theme.textTheme.labelLarge),
                  ),
                ),
                target(SchemeRole.badge, Badge.count(count: 3)),
              ],
            ),
            const SizedBox(height: 8),
            target(
              SchemeRole.incoming,
              MessageBubble(
                text: 'Как тебе цвета?',
                time: DateTime(2026, 1, 1, 12),
                mine: false,
                author: 'Саша',
                status: null,
              ),
            ),
            target(
              SchemeRole.outgoing,
              MessageBubble(
                text: 'Мне нравятся!',
                time: DateTime(2026, 1, 1, 12, 1),
                mine: true,
                author: 'Вы',
                status: MessageStatus.read,
              ),
            ),
            Row(
              children: [
                Image.asset(
                  'assets/theme_preview.png',
                  width: 72,
                  height: 36,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.none,
                  semanticLabel: 'Фото в сообщении',
                ),
                const Spacer(),
                Flexible(
                  child: FilledButton(
                    onPressed: () => select(SchemeRole.button),
                    child: const Text('Отправить'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
