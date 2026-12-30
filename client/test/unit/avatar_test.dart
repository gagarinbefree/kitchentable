import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kitchentable/avatars.dart';
import 'package:kitchentable/photo_storage.dart';
import 'package:kitchentable/avatar_editor.dart';
import 'package:material_ui/material_ui.dart';

class _Memory implements PhotoStorage {
  final files = <String, Uint8List>{};
  @override
  Future<void> write(String key, Uint8List bytes) async {
    files[key] = bytes;
  }

  @override
  Future<void> remove(String key) async {
    files.remove(key);
  }

  @override
  Future<Uint8List?> read(String key) async => files[key];
  @override
  Future<List<String>> keys() async => files.keys.toList();
}

void main() {
  test('two installations sync changes, reuse offline data and forget a deleted avatar', () async {
    final versions = StreamController<String?>.broadcast();
    final disks = [_Memory(), _Memory()];
    final lateDownload = Completer<Uint8List>();
    final first = 'a' * 32, second = 'b' * 32;
    final key = AvatarId.group('family').cacheKey(7);
    final seen = [<int?>[], <int?>[]];
    final subs = [
      for (int i = 0; i < 2; i++)
        watchAvatar(
          disks[i],
          key,
          () => versions.stream,
          (v) async =>
              v == first ? await lateDownload.future : Uint8List.fromList([42]),
        ).listen((bytes) => seen[i].add(bytes?.first)),
    ];
    await pumpEventQueue();
    versions.add(first);
    versions.add(second);
    await pumpEventQueue();
    lateDownload.complete(Uint8List.fromList([1]));
    await pumpEventQueue();
    for (final events in seen) {
      expect(events, [null, 42]);
    }
    for (final disk in disks) {
      expect(
        await watchAvatar(
          disk,
          key,
          null,
          (_) => throw StateError('offline'),
        ).first,
        [42],
      );
    }
    versions.add(null);
    await pumpEventQueue();
    for (final sub in subs) {
      await sub.cancel();
    }
    for (final events in seen) {
      expect(events, [null, 42, null]);
    }
    for (final disk in disks) {
      expect(disk.files, isEmpty);
    }
    await versions.close();
  });
  testWidgets('removing an existing photo requires confirmation', (
    tester,
  ) async {
    final id = AvatarId.group('family');
    final bytes = img.encodeJpg(img.Image(width: 256, height: 256));
    var removed = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          avatarProvider(id).overrideWith((_) => Stream.value(bytes)),
        ],
        child: MaterialApp(
          home: AvatarEditor(
            id: id,
            onSave: (photo) async {
              expect(photo, isNull);
              removed = true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final decision in ['Отмена', 'Удалить']) {
      await tester.ensureVisible(find.text('Удалить фото'));
      await tester.tap(find.text('Удалить фото'));
      await tester.pumpAndSettle();
      expect(removed, isFalse);
      await tester.tap(find.text(decision));
      await tester.pumpAndSettle();
    }
    expect(removed, isTrue);
  });

  test('crop stays inside the photo during drag, zoom and resize', () {
    final crop = AvatarCrop(900, 600);
    expect(crop.source, const Rect.fromLTWH(150, 0, 600, 600));
    crop.move(const Offset(2, -3));
    expect(crop.source, const Rect.fromLTWH(0, 0, 600, 600));
    crop.zoom(2);
    expect(crop.source, const Rect.fromLTWH(150, 150, 300, 300));
    crop.move(const Offset(-3, -3));
    expect(crop.source, const Rect.fromLTWH(600, 300, 300, 300));
    crop.zoom(1);
    expect(crop.source, const Rect.fromLTWH(300, 0, 600, 600));
  });

  test('a cached avatar exposes only JPEG bytes to a web Blob', () async {
    final jpeg = img.encodeJpg(img.Image(width: 256, height: 256));
    final disk = _Memory();
    for (final id in [AvatarId.user(42), const AvatarId.group('family')]) {
      final key = id.cacheKey(7);
      await disk.write(key, AvatarData('a' * 32, jpeg).pack());
      final bytes = (await watchAvatar(
        disk,
        key,
        null,
        (_) => throw StateError('offline'),
      ).first)!;
      // Flutter Web can create a Blob from the entire backing buffer.
      expect(bytes.offsetInBytes, 0);
      expect(bytes.buffer.asUint8List(), jpeg);
    }
  });

  test('the local copy is scoped by subscriber and version', () {
    final a = AvatarId.user(42);
    final b = AvatarId.group('42');
    expect(a.cacheKey(1), isNot(a.cacheKey(2)));
    expect(a.cacheKey(1), isNot(b.cacheKey(1)));
    final photo = AvatarData('a' * 32, Uint8List.fromList([1, 2, 3]));
    final restored = AvatarData.unpack(photo.pack())!;
    expect(restored.bytes, photo.bytes);
    expect(restored.version, photo.version);
    expect(AvatarData.unpack(Uint8List(3)), isNull);
  });

  testWidgets(
    'a custom avatar replaces the default icon but keeps the admin badge',
    (tester) async {
      final bytes = img.encodeJpg(img.Image(width: 256, height: 256));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            avatarProvider(AvatarId.user(100001))
                .overrideWith((_) => Stream.value(bytes)),
          ],
          child: MaterialApp(
            home: Avatar(
              AvatarId.user(100001),
              fallback: const Icon(Icons.person_outline),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.admin_panel_settings_outlined), findsOneWidget);
      expect(find.byIcon(Icons.person_outline), findsNothing);
    },
  );
  testWidgets('user can drag and save the visible crop on a small screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 530);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(Colors.red, BlendMode.src);
    canvas.drawRect(
      const Rect.fromLTWH(300, 0, 300, 300),
      Paint()..color = Colors.blue,
    );
    final picture = recorder.endRecording();
    final photo = await tester.runAsync(() => picture.toImage(600, 300));
    picture.dispose();
    Uint8List? result;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          avatarProvider(AvatarId.user(1))
              .overrideWith((_) => Stream.value(null)),
        ],
        child: MaterialApp(
          home: AvatarEditor(
            id: AvatarId.user(1),
            initialImage: photo,
            onSave: (bytes) async {
              result = bytes;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const Key('avatar-crop')),
      const Offset(-180, 0),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Сохранить'));
    await tester.tap(find.text('Сохранить'));
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0; result == null && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    });
    await tester.pumpAndSettle();
    expect(result!.length, lessThanOrEqualTo(65536));
    final decoded = img.decodeJpg(result!)!;
    expect(decoded.width, 256);
    expect(decoded.height, 256);
    expect(decoded.exif.isEmpty, isTrue);
    expect(decoded.getPixel(30, 128).b, greaterThan(200));
  });
}
