import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitchentable/camera_photo.dart';
import 'package:kitchentable/photo_transfer.dart';
import 'package:kitchentable/photo_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../photo_transfer_test.dart' show MemoryPhotos;

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE7sAAAAASUVORK5CYII=',
);

class TestLens implements StillCamera {
  bool active = false;
  bool denied = false;
  Uint8List bytes = png;
  int shots = 0;
  bool front = false;
  @override
  bool get canSwitch => true;
  @override
  Future<void> open({required bool front}) async {
    if (denied) throw Exception('access denied');
    this.front = front;
    active = true;
  }

  @override
  Widget preview() => Text(front ? 'front' : 'rear');
  @override
  Future<Uint8List> capture() async {
    shots++;
    return bytes;
  }

  @override
  Future<void> close() async => active = false;
}

class Outbox extends PhotoSync {
  Outbox()
    : super(
        () async => {},
        () => const Stream.empty(),
        12,
        MemoryPhotos(),
        (_) {},
      );
  final sent = <({int? peer, String? group, Uint8List data})>[];
  @override
  Future<String> enqueue(
    Uint8List bytes, {
    int? peer,
    String? group,
    int? roundSeconds,
    int? voiceSeconds,
    String? fileName,
  }) async {
    expect(roundSeconds, isNull);
    expect(voiceSeconds, isNull);
    sent.add((peer: peer, group: group, data: bytes));
    return 'id';
  }
}

void main() {
  late TestLens camera;
  late Outbox outbox;
  Future<void> open(
    WidgetTester tester, {
    bool group = false,
    bool denied = false,
  }) async {
    camera = TestLens()..denied = denied;
    outbox = Outbox();
    addTearDown(outbox.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [photoSyncProvider.overrideWithValue(outbox)],
        child: MaterialApp(
          home: Scaffold(
            body: AttachPhoto(
              peer: group ? null : 23,
              group: group ? 'friends' : null,
              createCamera: () => camera,
            ),
          ),
        ),
      ),
    );
    expect(find.byTooltip('Прикрепить'), findsOneWidget);
    expect(find.byTooltip('Записать кружочек'), findsOneWidget);
    await tester.tap(find.byTooltip('Сделать фото'));
    await tester.pumpAndSettle();
  }

  for (final group in [false, true]) {
    testWidgets(
      'camera previews and sends once to the current chat (group=$group)',
      (tester) async {
        await open(tester, group: group);
        expect(find.text('rear'), findsOneWidget);
        await tester.tap(find.byTooltip('Сменить камеру'));
        await tester.pumpAndSettle();
        expect(find.text('front'), findsOneWidget);
        await tester.tap(find.byTooltip('Снять'));
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsOneWidget);
        expect(camera.active, isFalse);
        expect(outbox.sent, isEmpty);
        await tester.tap(find.text('Переснять'));
        await tester.pumpAndSettle();
        expect(find.text('front'), findsOneWidget);
        await tester.tap(find.byTooltip('Снять'));
        await tester.pumpAndSettle();
        expect(camera.shots, 2);
        expect(outbox.sent, isEmpty);
        await tester.tap(find.text('Отправить'));
        await tester.pumpAndSettle();
        expect(outbox.sent.single.data, orderedEquals(png));
        expect(outbox.sent.single.peer, group ? null : 23);
        expect(outbox.sent.single.group, group ? 'friends' : null);
        expect(camera.active, isFalse);
      },
    );
  }

  testWidgets('a damaged capture is discarded before sending', (tester) async {
    await open(tester);
    camera.bytes = Uint8List(20);
    await tester.tap(find.byTooltip('Снять'));
    await tester.pumpAndSettle();
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('Отправить'), findsNothing);
    expect(outbox.sent, isEmpty);
    expect(camera.active, isFalse);
  });

  testWidgets('permission denial, retry, background and cancel never send', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await open(tester, denied: true);
    expect(find.textContaining('доступ к камере'), findsOneWidget);
    camera.denied = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(camera.active, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(camera.active, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(camera.active, isTrue);
    await tester.tap(find.byTooltip('Снять'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Отмена'));
    await tester.pumpAndSettle();
    expect(outbox.sent, isEmpty);
    expect(camera.active, isFalse);
    expect(find.byTooltip('Сделать фото'), findsOneWidget);
  });
}
