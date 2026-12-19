import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/link_draft.dart';
import 'package:kitchentable/link_widgets.dart';
import 'package:kitchentable/message_composer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kitchentable/links.dart';

void main() {
  testWidgets('one preview after typing, dismissal preserves the address', (
    tester,
  ) async {
    final requests = <Uri>[];
    final draft = LinkDraft((uri) async {
      requests.add(uri);
      return {'title': 'Кухня'};
    });
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageComposer(
            controller: draft,
            sending: false,
            onSend: () {},
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'https://example.org/');
    await tester.pump(const Duration(milliseconds: 500));
    const body = 'https://example.org/page https://second.example/';
    await tester.enterText(find.byType(TextField), body);
    await tester.pump(const Duration(milliseconds: 699));
    expect(requests, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(requests.single.toString(), 'https://example.org/page');
    expect(find.text('Кухня'), findsOneWidget);
    await tester.tap(find.byTooltip('Убрать предпросмотр'));
    await tester.pump();
    expect(draft.content.preview, isFalse);
    expect(draft.content.text, body);
    expect(find.text('Кухня'), findsNothing);
  });

  testWidgets(
    'card opens the original URL once without an intermediate route',
    (tester) async {
      const channel = MethodChannel('kitchentable/links');
      final opened = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        expect(call.method, 'open');
        opened.add(call.arguments as String);
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final link = LinkContent(
        'Смотри https://example.org/page#section',
        title: 'Кухня',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LinkCard(link, ink: Colors.black)),
        ),
      );
      expect(opened, isEmpty);
      await tester.tap(find.text('Кухня'));
      await tester.pumpAndSettle();
      expect(opened, ['https://example.org/page#section']);
      expect(find.byType(LinkCard), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  test('keeps captions, query and balanced parentheses for multiple links', () {
    final urls = linksIn(
      'См. (https://example.org/a(b)?n=2), и www.example.com.',
    ).toList();
    expect(urls.map((l) => l.uri.toString()), [
      'https://example.org/a(b)?n=2',
      'https://www.example.com',
    ]);
    expect(
      linksIn('javascript:alert(1) file:///tmp/a https://a:b@host.test'),
      isEmpty,
    );
  });

  test('a preview never overrides the destination and can be omitted', () {
    const text = 'Читайте https://example.org/article';
    final data = LinkContent.decode(
      utf8.encode(
        jsonEncode({
          'text': text,
          'title': 'Заголовок',
          'url': 'https://other.example',
        }),
      ),
    );
    expect(data.first.host, 'example.org');
    expect(LinkContent.decode(LinkContent(text).encode()).title, isEmpty);
  });
}
