import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';

// Keep in sync with the pre-Flutter splash in web/index.html.
bool isWinterSeason(DateTime local) =>
    (local.month == 12 && local.day >= 20) ||
    (local.month == 1 && local.day <= 14);

final localClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final winterSeasonProvider = Provider<bool>((ref) {
  final now = ref.watch(localClockProvider)();
  final midnight = DateTime(now.year, now.month, now.day + 1);
  final timer = Timer(midnight.difference(now), ref.invalidateSelf);
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  ref.onDispose(lifecycle.dispose);
  return isWinterSeason(now);
});

class SeasonalBody extends ConsumerWidget {
  const SeasonalBody({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final color = theme.extension<ChatBubbleTheme>() == null
        ? theme.colorScheme.onSurface
        : theme.colorScheme.primary;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (ref.watch(winterSeasonProvider))
          IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: SnowPainter(
                  color,
                  dark: theme.brightness == Brightness.dark,
                ),
              ),
            ),
          ),
        SafeArea(child: child),
      ],
    );
  }
}

class SnowPainter extends CustomPainter {
  const SnowPainter(this.color, {required this.dark});
  final Color color;
  final bool dark;

  // A single path per crystal keeps overlapping branches at the same opacity.
  static final _crystals = List.generate(3, (kind) {
    final path = Path();
    for (var i = 0; i < 6; i++) {
      final angle = math.pi * i / 3;
      final x = math.cos(angle), y = math.sin(angle);
      path.moveTo(0, 0);
      path.lineTo(x, y);
      for (final sign in [-1, 1]) {
        path.moveTo(.57 * x, .57 * y);
        path.lineTo(.79 * x - sign * .22 * y, .79 * y + sign * .22 * x);
        if (kind == 1) {
          path.moveTo(.31 * x, .31 * y);
          path.lineTo(.45 * x - sign * .14 * y, .45 * y + sign * .14 * x);
        }
      }
      if (kind == 2) {
        path.moveTo(.34 * x, .34 * y);
        path.lineTo(
          .34 * math.cos(angle + math.pi / 3),
          .34 * math.sin(angle + math.pi / 3),
        );
      }
    }
    return path;
  });

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    // Seed each row separately so resizing a desktop window only reveals more snow.
    const gap = 82.0;
    final minAlpha = dark ? .12 : .06;
    final variation = dark ? .05 : .03;
    for (var row = 0; row * gap < size.height; row++) {
      final random = math.Random(731 + row);
      for (var col = 0; col * gap < size.width; col++) {
        final x = (col + .23 + random.nextDouble() * .54) * gap;
        final y = (row + .23 + random.nextDouble() * .54) * gap;
        final radius = 8 + random.nextDouble() * 10;
        ink
          ..color = color.withValues(
            alpha: minAlpha + random.nextDouble() * variation,
          )
          ..strokeWidth = 1.3 / radius;
        canvas.save();
        canvas.translate(x, y);
        canvas.rotate(random.nextDouble() * math.pi / 3);
        canvas.scale(radius);
        canvas.drawPath(_crystals[random.nextInt(_crystals.length)], ink);
        canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(SnowPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.dark != dark;
}
