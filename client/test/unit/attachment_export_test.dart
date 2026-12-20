import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/chat_file.dart';
import 'package:kitchentable/document_tile.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../photo_transfer_test.dart' show MemoryPhotos;

const id = '50db95c4-f2de-42a8-9985-fea4b3812324';
final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE7sAAAAASUVORK5CYII=',
);

void main() {
  const channel = MethodChannel('kitchentable/documents');
  late MemoryPhotos disk;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) respond;
  setUp(() {
    disk = MemoryPhotos();
    calls = [];
    respond = (_) async => true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
          calls.add(call);
          return respond(call);
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> show(WidgetTester tester, Widget content) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          photoStorageProvider.overrideWithValue(disk),
          photoSyncProvider.overrideWithValue(null),
        ],
        child: MaterialApp(home: Scaffold(body: content)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('full-size photo exports once, in its original format', (
    tester,
  ) async {
    await disk.write('image-$id', png);
    final done = Completer<bool>();
    respond = (_) => done.future;
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => openPhoto(context, id),
          child: const Text('Фото'),
        ),
      ),
    );
    await tester.tap(find.text('Фото'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    final save = find.byTooltip('Сохранить в галерею');
    await tester.tap(save);
    await tester.tap(save);
    await tester.pump();
    expect(calls.single.method, 'savePhoto');
    expect(calls.single.arguments, {'id': id, 'extension': 'png'});
    done.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Фото сохранено в галерею'), findsOneWidget);
    expect(await disk.read('image-$id'), png);
  });

  testWidgets(
    'documents download separately from opening, and can retry a failure',
    (tester) async {
      await disk.write('file-$id', Uint8List(123));
      await show(
        tester,
        DocumentTile(
          id,
          ChatFile('План.pdf', 123),
          mine: false,
          ink: Colors.black,
          sentAt: null,
        ),
      );
      respond = (_) async => null;
      await tester.tap(find.text('План.pdf'));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'open');
      final save = find.byTooltip('Сохранить файл');
      respond = (_) async => throw PlatformException(code: 'write');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(calls.last.method, 'saveDocument');
      expect(calls.last.arguments, {'id': id, 'name': 'План.pdf'});
      expect(find.text('Не удалось сохранить файл'), findsOneWidget);
      respond = (_) async => true;
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Файл сохранён в Downloads'), findsOneWidget);
      expect(calls.length, 3);
      expect(await disk.read('file-$id'), hasLength(123));
    },
  );

  testWidgets('unavailable documents cannot be exported', (tester) async {
    await show(
      tester,
      DocumentTile(
        id,
        ChatFile('data.zip', 123),
        mine: false,
        ink: Colors.black,
        sentAt: null,
      ),
    );
    expect(find.byTooltip('Сохранить файл'), findsNothing);
    expect(calls, isEmpty);
  });
}
