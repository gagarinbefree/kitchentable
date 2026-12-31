import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/link_draft.dart';
import 'package:kitchentable/link_cover.dart';
import 'package:kitchentable/link_widgets.dart';
import 'package:kitchentable/message_composer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kitchentable/links.dart';
import 'package:url_launcher_platform_interface/link.dart' show LinkDelegate;
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _BrowserLauncher extends UrlLauncherPlatform {
  _BrowserLauncher(this.opened);
  final List<String> opened;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

void main() {
  const winter = 'https://gknw.tilda.ws/#rec1923247181';
  testWidgets('Windows mouse selects the second photo of the linked section', (
    tester,
  ) async {
    final first = img.encodePng(img.Image(width: 8, height: 6));
    final second = img.encodePng(img.Image(width: 9, height: 6));
    final draft = LinkDraft(
      (uri) async => {
        'image': base64Encode(first),
        if (previewAddress(uri).toString() == winter)
          'alternatives': [base64Encode(second)],
      },
    );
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
    await tester.enterText(find.byType(TextField), winter);
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byTooltip('Следующая обложка'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    final sent = LinkContent.decode((await draft.resolve()).encode());
    expect(sent.first.toString(), winter);
    expect(sent.image, second);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('only numeric Tilda record anchors are sent for preview', () {
    expect(previewAddress(Uri.parse(winter)).toString(), winter);
    for (final url in [
      'https://example.org/#rec1923247181',
      'https://gknw.tilda.ws.example.org/#rec1923247181',
      'https://gknw.tilda.ws/#access_token=secret',
      '$winter&key=secret',
    ]) {
      expect(previewAddress(Uri.parse(url)).hasFragment, isFalse);
    }
  });

  testWidgets('Windows can choose a local cover when a site has none', (
    tester,
  ) async {
    final local = img.encodePng(img.Image(width: 8, height: 6));
    final draft = LinkDraft((_) async => {}, pickCover: () async => local);
    addTearDown(draft.dispose);
    draft.text = winter;
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: DraftPreview(draft, sending: false))),
    );
    await tester.pump(const Duration(milliseconds: 701));
    await tester.tap(
      find.byTooltip('Выбрать обложку с устройства'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final sent = LinkContent.decode((await draft.resolve()).encode());
    expect(sent.first.toString(), winter);
    expect(sent.image, local);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets(
    'a slow site cannot overwrite a chosen cover or move it to another URL',
    (tester) async {
      final response = Completer<Map<String, dynamic>>();
      final local = img.encodePng(img.Image(width: 8, height: 6));
      final other = img.encodePng(img.Image(width: 10, height: 6));
      final draft = LinkDraft(
        (_) => response.future,
        pickCover: () async => local,
      );
      addTearDown(draft.dispose);
      draft.text = winter;
      await tester.pump(const Duration(milliseconds: 701));
      await draft.chooseCover();
      expect(draft.needsPreview, isFalse);
      response.complete({'image': base64Encode(other)});
      await tester.pump();
      expect(draft.content.image, local);
      draft.moveCover(1);
      expect(draft.content.image, other);
      final picking = draft.chooseCover();
      draft.text = 'https://gknw.tilda.ws/#rec1';
      await picking;
      expect(draft.content.image, isNull);
      draft.clear();
    },
  );

  testWidgets(
    'a Habr draft keeps eight choices and sends the selected last image',
    (tester) async {
      final covers = [
        for (var i = 1; i <= 9; i++)
          img.encodePng(img.Image(width: 8 + i, height: 6)),
      ];
      final draft = LinkDraft(
        (_) async => {
          'image': base64Encode(covers.first),
          'alternatives': covers.skip(1).map(base64Encode).toList(),
        },
        pickCover: () async => covers.last,
      );
      addTearDown(draft.dispose);
      draft.text = 'https://habr.com/ru/articles/1127206/';
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: DraftPreview(draft, sending: false))),
      );
      await tester.pump(const Duration(milliseconds: 701));
      await tester.pumpAndSettle();
      expect(find.text('1 / 8'), findsOneWidget);
      await tester.tap(find.byTooltip('Предыдущая обложка'));
      await tester.pumpAndSettle();
      expect(find.text('8 / 8'), findsOneWidget);
      expect(
        LinkContent.decode((await draft.resolve()).encode()).image,
        covers[7],
      );
      await draft.chooseCover();
      expect(draft.coverCount, 8);
      expect(draft.content.image, covers.last);
    },
  );

  test(
    '300 KiB cover survives transport, an oversized cover falls back to text',
    () {
      Uint8List png(int padding) => img.encodePng(
        img.Image(width: 8, height: 6, textData: {'Comment': 'x' * padding}),
      );
      final overhead = png(1).length - 1;
      for (final size in [300 * 1024, 300 * 1024 + 1]) {
        final image = png(size - overhead);
        expect(image.length, size);
        final received = LinkContent.decode(
          LinkContent(winter, image: image).encode(),
        );
        expect(received.image?.length, size == 300 * 1024 ? size : null);
        expect(received.text, winter);
      }
    },
  );

  test('local cover is resized and fits the link packet budget', () async {
    final png = img.encodePng(img.Image(width: 1500, height: 750));
    final cover = await prepareLinkCover(png);
    expect(cover.length, lessThanOrEqualTo(300 * 1024));
    final result = img.decodeJpg(cover)!;
    expect(result.width, 640);
    expect(result.height, 320);
    expect(
      LinkContent.decode(LinkContent(winter, image: cover).encode()).image,
      cover,
    );
  });

  testWidgets(
    'a late lookup cannot replace another link or a dismissed preview',
    (tester) async {
      final old = Completer<Map<String, dynamic>>();
      final current = Completer<Map<String, dynamic>>();
      final draft = LinkDraft(
        (uri) => uri.path == '/one' ? old.future : current.future,
      );
      addTearDown(draft.dispose);
      draft.text = 'https://example.org/one';
      await tester.pump(const Duration(milliseconds: 701));
      draft.text = 'https://example.org/two';
      await tester.pump(const Duration(milliseconds: 701));
      old.complete({
        'title': 'Old',
        'image': base64Encode(img.encodePng(img.Image(width: 4, height: 4))),
      });
      await tester.pump();
      expect(draft.coverCount, 0);
      expect(draft.needsPreview, isTrue);
      draft.dismiss();
      current.complete({'title': 'Current'});
      await tester.pump();
      expect(draft.content.preview, isFalse);
      expect(draft.content.title, isEmpty);
    },
  );

  testWidgets('editing keeps the saved cover before and after a fresh lookup', (
    tester,
  ) async {
    final saved = img.encodePng(img.Image(width: 6, height: 4));
    final other = img.encodePng(img.Image(width: 8, height: 4));
    final draft = LinkDraft(
      (_) async => {
        'image': base64Encode(other),
        'alternatives': [base64Encode(saved)],
      },
    );
    addTearDown(draft.dispose);
    const url = 'https://example.org/page';
    draft.text = url;
    draft.restorePreview(LinkContent(url, image: saved));
    draft.text = 'Изменено $url';
    expect(draft.needsPreview, isFalse);
    expect((await draft.resolve()).image, saved);
    await tester.pump(const Duration(milliseconds: 701));
    expect(draft.coverCount, 2);
    expect(draft.content.image, saved);
    draft.moveCover(1);
    expect(draft.content.image, other);
  });

  testWidgets('draft cycles valid covers and only sends the chosen image', (
    tester,
  ) async {
    final first = img.encodePng(img.Image(width: 8, height: 6));
    final second = img.encodePng(img.Image(width: 9, height: 6));
    final draft = LinkDraft(
      (uri) async => {
        'image': base64Encode(first),
        if (uri.path == '/one')
          'alternatives': [
            'not valid',
            base64Encode(first),
            base64Encode(second),
          ],
      },
    );
    addTearDown(draft.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: MessageComposer(
              controller: draft,
              sending: false,
              onSend: () {},
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'https://example.org/one');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(draft.content.image, first);
    await tester.tap(find.byTooltip('Следующая обложка'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField),
      'Текст https://example.org/one',
    );
    await tester.pumpAndSettle();
    final sent = jsonDecode(utf8.decode((await draft.resolve()).encode()));
    expect(sent['image'], base64Encode(second));
    expect(sent.containsKey('alternatives'), isFalse);
    await tester.drag(find.byType(Image), const Offset(95, 0));
    await tester.pumpAndSettle();
    expect(draft.content.image, first);
    await tester.tap(find.byTooltip('Предыдущая обложка'));
    await tester.pumpAndSettle();
    expect(draft.content.image, second);
    await tester.enterText(find.byType(TextField), 'https://example.org/two');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(draft.content.image, first);
    expect(find.byTooltip('Следующая обложка'), findsNothing);
    expect(tester.takeException(), isNull);
  });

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
      if (kIsWeb) {
        final previous = UrlLauncherPlatform.instance;
        UrlLauncherPlatform.instance = _BrowserLauncher(opened);
        addTearDown(() => UrlLauncherPlatform.instance = previous);
      }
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

  testWidgets(
    'a mouse opens the second saved address independently of the card',
    (tester) async {
      final opened = <String>[];
      final previous = UrlLauncherPlatform.instance;
      UrlLauncherPlatform.instance = _BrowserLauncher(opened);
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      const text = 'example.org/a\nhttps://example.net/b?q=1#c';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkCard(LinkContent(text, saved: true), ink: Colors.black),
          ),
        ),
      );
      final label = find.text(text, findRichText: true);
      await tester.tapAt(
        tester.getBottomLeft(label) + const Offset(12, -8),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(opened, ['https://example.net/b?q=1#c']);
      await tester.tap(find.text('example.org'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(opened.last, 'https://example.org/a');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  test(
    'bare web addresses are local to saved notes and retain their targets',
    () {
      const text =
          'См. (example.org/a(b)?id=1#abc), www.site.com. https://test.org/end';
      final note = LinkContent(text, saved: true);
      expect(note.links.map((m) => m.uri.toString()), [
        'https://example.org/a(b)?id=1#abc',
        'https://www.site.com',
        'https://test.org/end',
      ]);
      expect(linksIn('example.org/private'), isEmpty);
      expect(
        linksIn(
          'user@example.org photo.jpg todo.txt file:///tmp/site.com ftp://site.com '
          'javascript:example.org https://a:b@host.test',
          saved: true,
        ),
        isEmpty,
      );
    },
  );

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
