@TestOn('vm')
library;

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/appearance.dart';
import 'package:kitchentable/message_bubble.dart';
import 'package:kitchentable/message_reactions.dart';
import 'package:kitchentable/spectrum_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final mine in [false, true]) {
    testWidgets('reactions share the message background, mine=$mine', (
      tester,
    ) async {
      const key = ValueKey('bubble');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            initialAppearanceProvider.overrideWithValue(
              const Appearance(active: 'light'),
            ),
          ],
          child: MaterialApp(
            theme: spectrumLight,
            home: Scaffold(
              body: RepaintBoundary(
                key: key,
                child: MessageBubble(
                  author: 'Name',
                  mine: mine,
                  text: 'Hello',
                  time: null,
                  status: null,
                  reactions: MessageReactions(
                    id: '1',
                    viewer: 1,
                    votes: const {2: 1, 3: -1},
                    mine: mine,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final bubble = find.byKey(key);
      final origin = tester.getTopLeft(bubble);
      final frame = tester
          .renderObject<RenderRepaintBoundary>(bubble)
          .toImageSync();
      addTearDown(frame.dispose);
      final bytes = await tester.runAsync(
        () => frame.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      Color pixel(Offset point) {
        final local = point - origin;
        final i = 4 * (local.dy.floor() * frame.width + local.dx.floor());
        return Color.fromARGB(
          bytes!.getUint8(i + 3),
          bytes.getUint8(i),
          bytes.getUint8(i + 1),
          bytes.getUint8(i + 2),
        );
      }

      final scheme = spectrumLight.colorScheme;
      final background = mine
          ? scheme.primaryContainer
          : scheme.surfaceContainerHigh;
      for (final icon in [
        mine ? Icons.thumb_up : Icons.thumb_up_outlined,
        mine ? Icons.thumb_down : Icons.thumb_down_outlined,
      ]) {
        // Sample the empty padding just to the left of the thumb.
        final rect = tester.getRect(find.byIcon(icon));
        expect(pixel(rect.centerLeft - const Offset(4, 0)), background);
      }
      final counts = tester.widgetList<Text>(find.text('1'));
      expect(counts, hasLength(2));
      for (final count in counts) {
        expect(
          count.style?.color,
          mine ? scheme.onPrimaryContainer : scheme.onSurface,
        );
      }
    });
  }
}
