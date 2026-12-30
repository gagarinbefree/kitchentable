import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'firebase_transport.dart';
import 'photo_storage.dart';
import 'photo_transfer.dart';
import 'room_transport.dart';
import 'saved_notes.dart';

class AvatarId {
  AvatarId.user(int number) : kind = 'user', id = number.toString();
  const AvatarId.group(this.id) : kind = 'group';
  AvatarId.saved(int owner) : kind = 'saved', id = owner.toString();
  final String kind;
  final String id;
  String get path => '${kind}Avatars/$id';
  String cacheKey(int owner) => 'avatar-$owner-$kind-$id';
  Uri get uri => Uri.parse('$chatServer/photos/avatar/$kind/$id');
  bool get admin => kind == 'user' && id == '$administratorNumber';
  @override
  bool operator ==(Object other) =>
      other is AvatarId && kind == other.kind && id == other.id;
  @override
  int get hashCode => Object.hash(kind, id);
}

class AvatarData {
  AvatarData(this.version, this.bytes);
  final String version;
  final Uint8List bytes;
  Uint8List pack() => Uint8List.fromList([...ascii.encode(version), ...bytes]);
  static AvatarData? unpack(Uint8List? bytes) {
    if (bytes == null || bytes.length <= 32 || bytes.length > 65536 + 32) {
      return null;
    }
    final version = String.fromCharCodes(bytes, 0, 32);
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(version)) return null;
    // Flutter Web's createImageBitmap path uses the entire backing buffer.
    // Copy the JPEG so the version prefix never reaches the browser decoder.
    return AvatarData(version, bytes.sublist(32));
  }
}

class AvatarApi {
  AvatarApi(this.api);
  final FirebaseDirect api;
  Stream<String?> versions(AvatarId id) => api.database
      .doc(id.path)
      .snapshots(includeMetadataChanges: true)
      .where(
        (doc) => !doc.metadata.isFromCache && !doc.metadata.hasPendingWrites,
      )
      .map((doc) => doc.data()?['version'] as String?)
      .distinct();

  Future<Uint8List> fetch(AvatarId id, String version) async {
    final response = await http
        .get(
          id.uri.replace(queryParameters: {'version': version}),
          headers: await api.apiHeaders(),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 || response.bodyBytes.length > 65536) {
      throw const FormatException('Не удалось загрузить фото');
    }
    return response.bodyBytes;
  }

  Future<void> change(AvatarId id, Uint8List? jpeg) async {
    final headers = await api.apiHeaders();
    final response =
        await (jpeg == null
                ? http.post(Uri.parse('${id.uri}/remove'), headers: headers)
                : http.put(
                    id.uri,
                    headers: {...headers, 'Content-Type': 'image/jpeg'},
                    body: jpeg,
                  ))
            .timeout(const Duration(seconds: 20));
    if (response.statusCode == 429) {
      throw const FormatException(
        'Лимит изменений фото за час исчерпан. Попробуйте позже.',
      );
    }
    if (response.statusCode == 403) {
      throw const FormatException('Нет прав на изменение фото.');
    }
    if (response.statusCode != 200 && response.statusCode != 204) {
      throw const FormatException('Не удалось сохранить фото.');
    }
  }
}

final avatarApiProvider = Provider<AvatarApi?>((ref) {
  final api = ref.watch(directTransportProvider);
  final online = ref.watch(
    directChatProvider.select((s) => s.connection == Connection.online),
  );
  return online && api is FirebaseDirect ? AvatarApi(api) : null;
});

final avatarProvider = StreamProvider.autoDispose.family<Uint8List?, AvatarId>((
  ref,
  id,
) {
  final owner = ref.watch(directChatProvider.select((s) => s.number));
  if (id.kind == 'saved') {
    if (owner == null || id.id != '$owner') return Stream.value(null);
    final photo = ref.watch(
      savedProfileProvider(owner).select((s) => s['photo']),
    );
    if (photo is! String || photo.isEmpty) return Stream.value(null);
    try {
      return Stream.value(base64Decode(photo));
    } on FormatException {
      return Stream.value(null);
    }
  }
  if (owner == null || ref.watch(directTransportProvider) is! FirebaseDirect) {
    return Stream.value(null);
  }
  final api = ref.watch(avatarApiProvider);
  final disk = ref.watch(photoStorageProvider);
  return watchAvatar(
    disk,
    id.cacheKey(owner),
    api == null ? null : () => api.versions(id),
    (v) => api!.fetch(id, v),
  );
});

// A single stream per visible identity. Never let a slow download overwrite a newer version.
Stream<Uint8List?> watchAvatar(
  PhotoStorage disk,
  String key,
  Stream<String?> Function()? versions,
  Future<Uint8List> Function(String) download,
) {
  return Stream.multi((out) {
    StreamSubscription<String?>? sub;
    Timer? retry;
    var stopped = false;
    var generation = 0;
    AvatarData? cached;
    Future<void> writes = Future.value();
    void persist(AvatarData? data) {
      writes = writes
          .then((_) async {
            if (data == null) {
              await disk.remove(key);
            } else {
              await disk.write(key, data.pack());
            }
          })
          .catchError((Object _) {});
    }

    Future<void> update(String? version, int current) async {
      if (stopped || generation != current) return;
      if (version == null) {
        if (cached == null) return;
        cached = null;
        persist(null);
        out.add(null);
        return;
      }
      if (version == cached?.version) return;
      try {
        final bytes = await download(version);
        if (stopped || generation != current) return;
        cached = AvatarData(version, bytes);
        persist(cached);
        out.add(bytes);
      } catch (_) {
        if (!stopped && current == generation) {
          retry = Timer(
            const Duration(seconds: 20),
            () => update(version, current),
          );
        }
      }
    }

    void listen() {
      if (stopped || versions == null) return;
      try {
        sub = versions().listen(
          (v) {
            retry?.cancel();
            unawaited(update(v, ++generation));
          },
          onError: (Object error) {
            if (stopped) return;
            retry?.cancel();
            ++generation;
            unawaited(sub?.cancel());
            if (error is FirebaseException &&
                error.code == 'permission-denied') {
              unawaited(update(null, generation));
            }
            retry = Timer(const Duration(minutes: 1), listen);
          },
        );
      } catch (_) {
        retry = Timer(const Duration(seconds: 20), listen);
      }
    }

    out.onCancel = () async {
      stopped = true;
      retry?.cancel();
      await sub?.cancel();
      await writes;
    };
    unawaited(() async {
      try {
        cached = AvatarData.unpack(await disk.read(key));
      } catch (_) {}
      if (stopped) return;
      out.add(cached?.bytes);
      listen();
    }());
  });
}

class Avatar extends ConsumerWidget {
  const Avatar(
    this.id, {
    required this.fallback,
    this.size = 36,
    this.photoPadding,
    super.key,
  });
  final AvatarId id;
  final Widget fallback;
  final double size;
  final EdgeInsets? photoPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = ref.watch(avatarProvider(id)).value;
    if (bytes == null) return fallback;
    final colors = Theme.of(context).colorScheme;
    final photo = SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipOval(
            child: Image.memory(
              bytes,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Center(child: fallback),
            ),
          ),
          if (id.admin)
            Positioned(
              right: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.surface,
                ),
                child: Icon(
                  Icons.admin_panel_settings_outlined,
                  color: colors.primary,
                  size: size * .46,
                ),
              ),
            ),
        ],
      ),
    );
    final padding = photoPadding;
    return padding == null ? photo : Padding(padding: padding, child: photo);
  }
}
