import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'localization.dart';
import 'appearance.dart';

class ChatDateChip extends StatelessWidget {
  const ChatDateChip(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fill = theme.extension<ChatBubbleTheme>()?.dateChip;
    final ink = fill == null ? theme.colorScheme.onSurface : readableInk(fill);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: fill ?? ink.withValues(alpha: .13),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(color: ink),
      ),
    );
  }
}

String chatDayLabel(DateTime day, DateTime today) {
  if (DateUtils.isSameDay(day, today)) return strings.today;
  if (DateUtils.isSameDay(
    day,
    DateTime(today.year, today.month, today.day - 1),
  )) {
    return strings.yesterday;
  }
  final months = [
    strings.january,
    strings.february,
    strings.march,
    strings.april,
    strings.may,
    strings.june,
    strings.july,
    strings.august,
    strings.september,
    strings.october,
    strings.november,
    strings.december,
  ];

  if (strings.localeName == 'en') {
    final date = '${months[day.month - 1]} ${day.day}';
    return day.year == today.year ? date : '$date, ${day.year}';
  }
  final date = '${day.day} ${months[day.month - 1]}';
  return day.year == today.year ? date : '$date ${day.year}';
}

/// Both callbacks use newest-first indices. The heading stays with the
/// oldest visible entry of its day as earlier pages are added.
class ChatHistoryList extends StatefulWidget {
  const ChatHistoryList({
    required this.controller,
    required this.itemCount,
    required this.timeAt,
    required this.itemBuilder,
    this.earlier,
    super.key,
  });

  final ScrollController controller;
  final int itemCount;
  final DateTime? Function(int) timeAt;
  final IndexedWidgetBuilder itemBuilder;
  final Widget? earlier;

  @override
  State<ChatHistoryList> createState() => _ChatHistoryListState();
}

class _ChatHistoryListState extends State<ChatHistoryList> {
  late final AppLifecycleListener _lifecycle;
  late DateTime _today;
  Timer? _midnight;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _updateDay();
  }

  void _refresh() => setState(_updateDay);

  void _updateDay() {
    final now = DateTime.now();
    _today = DateUtils.dateOnly(now);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _midnight?.cancel();
    _midnight = Timer(tomorrow.difference(now), _refresh);
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  // Pending group posts have no server timestamp yet.
  DateTime _local(int index) => widget.timeAt(index)?.toLocal() ?? _today;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: widget.controller,
      reverse: true,
      padding: const EdgeInsets.all(16),
      itemCount: widget.itemCount + (widget.earlier == null ? 0 : 1),
      itemBuilder: (context, index) {
        if (index == widget.itemCount) return widget.earlier!;
        final time = _local(index);
        final startsDay =
            index + 1 == widget.itemCount ||
            !DateUtils.isSameDay(time, _local(index + 1));
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (startsDay)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 12),
                child: Semantics(
                  header: true,
                  child: ChatDateChip(chatDayLabel(time, _today)),
                ),
              ),
            widget.itemBuilder(context, index),
          ],
        );
      },
    );
  }
}
