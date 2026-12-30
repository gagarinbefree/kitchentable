import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'appearance.dart';
import 'chat_history_list.dart';
import 'menu_label.dart';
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
  late Map<SchemeRole, Color> colors;
  late SchemeFont font;
  late SchemePalette palette;
  late int scale;
  final random = Random();
  SchemeRole role = SchemeRole.background;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    final a = ref.read(appearanceProvider);
    final source = widget.existing ?? a.current;
    colors = source?.colors ?? presetColors(a.isLight);
    font = source?.font ?? SchemeFont.zxSpectrum;
    palette = source?.palette ?? SchemePalette.zxSpectrum;
    scale = source?.scale ?? 100;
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
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.appearanceSaveError)));
      }
    }
  }

  UserScheme get draft =>
      UserScheme(colors, font: font, palette: palette, scale: scale);

  Future<void> save() =>
      persist(() => ref.read(appearanceProvider.notifier).save(draft));

  Future<void> remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(strings.deleteTheme),
        content: Text(widget.existing!.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(strings.labelDelete),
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
    final applied = ref.watch(appearanceProvider).current?.scale ?? 100;
    final theme = customTheme(draft);
    void selectRole(SchemeRole next) => setState(() => role = next);
    return Scaffold(
      appBar: AppBar(title: Text(context.strings.themeEditor)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<SchemeFont>(
                    key: ValueKey(font),
                    initialValue: font,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.strings.font,
                    ),
                    items: [
                      for (final option in SchemeFont.values)
                        DropdownMenuItem(
                          value: option,
                          child: MenuLabel(
                            Icons.font_download_outlined,
                            option.family,
                            style: TextStyle(
                              fontFamily: option.family,
                              overflow: TextOverflow.ellipsis,
                            ),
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
                  DropdownButtonFormField<int>(
                    initialValue: scale,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.strings.interfaceScale,
                    ),
                    items: [
                      for (final percent in UserScheme.scales)
                        DropdownMenuItem(
                          value: percent,
                          child: Text('$percent%'),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (next) {
                            if (next != null) setState(() => scale = next);
                          },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<SchemePalette>(
                    key: ValueKey(palette),
                    initialValue: palette,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.strings.palette,
                    ),
                    items: [
                      for (final option in SchemePalette.values)
                        DropdownMenuItem(
                          value: option,
                          child: _PaletteSample(option),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (next) {
                            if (next == null || next == palette) return;
                            setState(() {
                              colors = palette.remap(colors, next);
                              palette = next;
                            });
                          },
                  ),
                  const SizedBox(height: 12),
                  Theme(
                    data: theme,
                    child: LayoutBuilder(
                      builder: (context, bounds) => FittedBox(
                        child: SizedBox(
                          width: bounds.maxWidth * applied / scale,
                          child: _Preview(select: selectRole),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            final palettes = SchemePalette.values.toList()
                              ..remove(palette);
                            palette = palettes[random.nextInt(palettes.length)];
                            colors = randomPalette(random, palette);
                            final choices = SchemeFont.values.toList()
                              ..remove(font);
                            font = choices[random.nextInt(choices.length)];
                          }),
                    icon: const Icon(Icons.casino_outlined),
                    label: Text(context.strings.randomTheme),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<SchemeRole>(
                    key: ValueKey(role),
                    initialValue: role,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.strings.element,
                    ),
                    items: [
                      for (final r in SchemeRole.values)
                        DropdownMenuItem(
                          value: r,
                          child: MenuLabel(switch (r) {
                            SchemeRole.background => Icons.wallpaper_outlined,
                            SchemeRole.outgoing => Icons.north_east,
                            SchemeRole.incoming => Icons.south_west,
                            SchemeRole.button => Icons.smart_button_outlined,
                            SchemeRole.badge => Icons.mark_chat_unread_outlined,
                            SchemeRole.dateChip =>
                              Icons.calendar_today_outlined,
                          }, r.label),
                        ),
                    ],
                    onChanged: (r) {
                      if (r != null) selectRole(r);
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (role == SchemeRole.dateChip)
                        ChoiceChip(
                          label: Text(context.strings.auto),
                          selected: !colors.containsKey(role),
                          onSelected: (_) => setState(
                            () => colors = {...colors}..remove(role),
                          ),
                        ),
                      for (final (color, label) in palette.swatches)
                        Semantics(
                          selected: colors[role] == color,
                          child: IconButton(
                            tooltip: label,
                            onPressed: () => setState(
                              () => colors = {...colors, role: color},
                            ),
                            icon: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Theme.of(context).colorScheme.outline,
                                ),
                              ),
                              child: colors[role] == color
                                  ? Icon(
                                      Icons.check,
                                      color: readableInk(color),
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
                    child: Text(context.strings.saveAndApply),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => Navigator.pop(context),
                    child: Text(context.strings.cancel),
                  ),
                  if (widget.existing != null)
                    TextButton(
                      onPressed: busy ? null : remove,
                      child: Text(context.strings.deleteThemeDetail),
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

class _PaletteSample extends StatelessWidget {
  const _PaletteSample(this.palette);
  final SchemePalette palette;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 460;
    final label = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(palette.label, maxLines: 1),
    );
    final strip = ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (color, _) in palette.swatches)
            SizedBox(
              width: compact ? 5 : 6,
              height: 16,
              child: ColoredBox(color: color),
            ),
        ],
      ),
    );
    return Row(
      children: [
        const Icon(Icons.palette_outlined, size: 20),
        const SizedBox(width: 12),
        Expanded(child: label),
        if (MediaQuery.sizeOf(context).width >= 280) ...[
          const SizedBox(width: 8),
          strip,
        ],
      ],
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
                    Text(
                      context.strings.preview,
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                ),
                target(SchemeRole.badge, Badge.count(count: 3)),
              ],
            ),
            target(
              SchemeRole.dateChip,
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Center(
                  heightFactor: 1.4,
                  child: ChatDateChip(context.strings.today),
                ),
              ),
            ),
            target(
              SchemeRole.incoming,
              MessageBubble(
                text: context.strings.howDoYouLikeTheColors,
                time: DateTime(2026, 1, 1, 12),
                mine: false,
                author: context.strings.sasha,
                status: null,
              ),
            ),
            target(
              SchemeRole.outgoing,
              MessageBubble(
                text: context.strings.iLikeThem,
                time: DateTime(2026, 1, 1, 12, 1),
                mine: true,
                author: context.strings.you,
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
                  semanticLabel: context.strings.photoInMessage,
                ),
                const Spacer(),
                Flexible(
                  child: FilledButton(
                    onPressed: () => select(SchemeRole.button),
                    child: Text(context.strings.send),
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
