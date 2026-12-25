import 'package:material_ui/material_ui.dart';

import 'client_platform.dart';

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
    final android = isAndroidDevice;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final bar = LinearProgressIndicator(
      value: value,
      color: color,
      backgroundColor: backgroundColor,
      minHeight: minHeight ?? (android ? 6 : null),
      borderRadius: borderRadius,
    );
    // Material already animates an indeterminate bar.
    if (value == null || !active || (reduced && !android)) {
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
                // Keep transfer activity visible on Android even when the OS
                // disables transitions. Use a slower pass without flashing.
                duration: Duration(milliseconds: reduced ? 2100 : 1400),
                builder: (_, x, child) => FractionalTranslation(
                  translation: Offset(x, 0),
                  child: child,
                ),
                child: DecoratedBox(
                  key: const ValueKey('progress-sweep'),
                  decoration: BoxDecoration(
                    gradient: android
                        ? _androidSweep
                        : const LinearGradient(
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

// Dark edges keep the white marker visible on bright fills and light tracks.
// The solid centre stays several pixels wide even on the 48 dp upload bar.
const _androidSweep = LinearGradient(
  begin: Alignment(-.4, 0),
  end: Alignment(.4, 0),
  stops: [0, .22, .36, .64, .78, 1],
  colors: [
    Color(0x00000000),
    Color(0xD9000000),
    Color(0xFFFFFFFF),
    Color(0xFFFFFFFF),
    Color(0xD9000000),
    Color(0x00000000),
  ],
);
