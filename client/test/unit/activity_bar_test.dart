@TestOn('vm')
library;

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/activity_bar.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      'Android paints a moving marker at unchanged progress, reduced=$reduced',
      (tester) async {
        const boundary = ValueKey('bar-pixels');
        for (final width in [48.0, 320.0]) {
          Future<void> render(double fraction) => tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(disableAnimations: reduced),
                child: Center(
                  child: RepaintBoundary(
                    key: boundary,
                    child: SizedBox(
                      width: width,
                      child: ActivityBar(
                        value: fraction,
                        color: Colors.cyan,
                        backgroundColor: Colors.black,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          Future<int> marker() async {
            final bar = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(boundary),
            );
            final frame = bar.toImageSync();
            try {
              final bytes = await tester.runAsync(
                () => frame.toByteData(format: ui.ImageByteFormat.rawRgba),
              );
              final middle = (frame.height ~/ 2) * frame.width;
              for (var x = 0; x < frame.width; x++) {
                // Only the moving white marker has a strong red channel.
                if (bytes!.getUint8((middle + x) * 4) >= 210) return x;
              }
              fail('No high-contrast marker on the $width px bar');
            } finally {
              frame.dispose();
            }
          }

          await render(0);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 540));
          final start = await marker();
          await render(.42);
          await tester.pump(const Duration(milliseconds: 250));
          final afterUpdate = await marker();
          expect(afterUpdate, greaterThan(start));
          await tester.pump(const Duration(milliseconds: 180));
          expect(await marker(), greaterThan(afterUpdate));
          expect(
            tester
                .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator),
                )
                .value,
            .42,
          );
          await tester.pumpWidget(const SizedBox());
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
