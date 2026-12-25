import 'package:material_ui/material_ui.dart';

class MenuLabel extends StatelessWidget {
  const MenuLabel(this.icon, this.label, {this.style, super.key});

  final IconData icon;
  final String label;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 12,
    children: [
      Icon(icon, size: 20, color: DefaultTextStyle.of(context).style.color),
      Flexible(child: Text(label, style: style)),
    ],
  );
}
