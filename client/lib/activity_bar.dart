import 'package:material_ui/material_ui.dart';

/// The fill tracks real progress. The moving highlight only signals activity
/// between server acknowledgements, including the wait for the first chunk.
class ActivityBar extends StatelessWidget {
  const ActivityBar({
    super.key,
    this.value,
    this.color,
    this.backgroundColor,
    this.minHeight,
    this.borderRadius,
    this.active = true,
  });

  final double? value;
  final Color? color;
  final Color? backgroundColor;
  final double? minHeight;
  final BorderRadius? borderRadius;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final bar = LinearProgressIndicator(
      value: value,
      color: color,
      backgroundColor: backgroundColor,
      minHeight: minHeight,
      borderRadius: borderRadius,
    );
    // Material already animates an indeterminate bar.
    if (value == null || !active || MediaQuery.disableAnimationsOf(context)) {
      return bar;
    }
    return RepaintBoundary(
      child: Stack(
        children: [
          bar,
          Positioned.fill(
            child: ClipRRect(
              borderRadius: borderRadius ?? BorderRadius.zero,
              child: RepeatingAnimationBuilder<double>(
                animatable: Tween(begin: -.7, end: .7),
                duration: const Duration(milliseconds: 1400),
                builder: (_, x, child) => FractionalTranslation(
                  translation: Offset(x, 0),
                  child: child,
                ),
                child: const DecoratedBox(
                  key: ValueKey('progress-sweep'),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment(-.4, 0),
                      end: Alignment(.4, 0),
                      colors: [
                        Color(0x00000000),
                        Color(0x55000000),
                        Color(0xB3FFFFFF),
                        Color(0x00FFFFFF),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
