import 'package:material_ui/material_ui.dart';

// Keep the Navigator in the same subtree when the user changes schemes.
class InterfaceScale extends StatelessWidget {
  const InterfaceScale({required this.factor, required this.child, super.key});

  final double factor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final size = bounds.biggest / factor;
        return MediaQuery(
          data: media.copyWith(
            size: size,
            devicePixelRatio: media.devicePixelRatio * factor,
            padding: media.padding / factor,
            viewPadding: media.viewPadding / factor,
            viewInsets: media.viewInsets / factor,
            systemGestureInsets: media.systemGestureInsets / factor,
          ),
          child: FittedBox(
            child: SizedBox.fromSize(size: size, child: child),
          ),
        );
      },
    );
  }
}

// Both corners must be in screen coordinates, including the scale.
Rect screenBounds(RenderBox box) => Rect.fromPoints(
  box.localToGlobal(Offset.zero),
  box.localToGlobal(box.size.bottomRight(Offset.zero)),
);
