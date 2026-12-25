import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'client_platform.dart';
import 'windows_update.dart';

const _repository = 'gagarinbefree/kitchentable';
const _apkName = 'KitchenTable-Android.apk';
const _zipName = 'KitchenTable-Windows-x64.zip';
const _native = MethodChannel('kitchentable/updates');
final updatesProvider = Provider((ref) => AppUpdates());

class AppRelease {
  const AppRelease(
    this.code,
    this.version,
    this.size,
    this.digest, {
    this.windows = false,
  });
  final bool windows;
  final int code;
  final String version;
  final int size;
  final String digest;

  Uri get url => Uri.https(
    'github.com',
    '/$_repository/releases/download/v$version/${windows ? _zipName : _apkName}',
  );
}

AppRelease? findUpdate(
  Map<String, dynamic> release,
  int installed, {
  bool windows = false,
}) {
  if (release['draft'] == true || release['prerelease'] == true) return null;
  final tag = release['tag_name'];
  final match = tag is String
      ? RegExp(r'^v([1-9][0-9]{0,3})\.0\.(0|[1-9][0-9]{0,5})$').firstMatch(tag)
      : null;
  if (match == null) throw const FormatException('Unknown release tag');
  // The original 1.0.x releases used the patch alone as their Android code.
  final major = int.parse(match[1]!);
  final code = (major == 1 ? 0 : major * 1000000) + int.parse(match[2]!);
  if (code > 2100000000) throw const FormatException('Invalid version code');
  if (code <= installed) return null;
  final assets = release['assets'];
  if (assets is List) {
    for (final asset in assets.whereType<Map>()) {
      if (asset['state'] != 'uploaded' ||
          asset['name'] != (windows ? _zipName : _apkName)) {
        continue;
      }
      final digest = asset['digest'];
      final size = asset['size'];
      if (size is int &&
          size > 0 &&
          digest is String &&
          RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest)) {
        return AppRelease(
          code,
          match[0]!.substring(1),
          size,
          digest.substring(7),
          windows: windows,
        );
      }
    }
  }
  throw const FormatException('Release package unavailable');
}

typedef UpdateCheck = ({String installed, AppRelease? available});

class AppUpdates {
  Future<UpdateCheck> check() async {
    if (isWindowsDesktop) unawaited(cleanCompletedUpdates());
    final info = (await _native.invokeMapMethod<String, dynamic>('installed'))!;
    final client = http.Client();
    try {
      final response = await client
          .get(
            Uri.https('api.github.com', '/repos/$_repository/releases/latest'),
            headers: {
              'Accept': 'application/vnd.github+json',
              'User-Agent': isWindowsDesktop
                  ? 'KitchenTable-Windows'
                  : 'KitchenTable-Android',
            },
          )
          .timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) {
        throw const HttpException('Release lookup failed');
      }
      return (
        installed: info['name'] as String,
        available: findUpdate(
          jsonDecode(response.body) as Map<String, dynamic>,
          info['code'] as int,
          windows: isWindowsDesktop,
        ),
      );
    } finally {
      client.close();
    }
  }

  Future<String> install(
    AppRelease release,
    http.Client client,
    void Function(double) progress,
    bool Function() active,
  ) async {
    if (release.windows != isWindowsDesktop) {
      throw const FormatException('Wrong platform');
    }
    if (release.windows) {
      return installWindowsUpdate(
        release.version,
        release.digest,
        (file) => _download(release, file, client, progress),
        active,
        () => _native.invokeMethod<void>('close'),
      );
    }
    final directory = (await _native.invokeMethod<String>('directory'))!;
    await _download(release, File('$directory/update.apk'), client, progress);
    if (!active()) return 'cancelled';
    await _native.invokeMethod<void>('verify', release.code);
    if (!active()) return 'cancelled';
    return (await _native.invokeMethod<String>('install', release.code))!;
  }

  Future<void> _download(
    AppRelease release,
    File package,
    http.Client client,
    void Function(double) progress,
  ) async {
    Future<bool> valid(File file) async =>
        await file.exists() &&
        await file.length() == release.size &&
        (await sha256.bind(file.openRead()).first).toString() == release.digest;
    if (!await valid(package)) {
      final temp = File(
        '${package.path}.${DateTime.now().microsecondsSinceEpoch}.part',
      );
      try {
        final response = await client
            .send(http.Request('GET', release.url))
            .timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) {
          throw const HttpException('Download failed');
        }
        final sink = temp.openWrite();
        var bytes = 0;
        try {
          await sink.addStream(
            response.stream.timeout(const Duration(seconds: 30)).map((chunk) {
              bytes += chunk.length;
              if (bytes > release.size) {
                throw const FormatException('Unexpected package size');
              }
              progress(bytes / release.size);
              return chunk;
            }),
          );
        } finally {
          await sink.close();
        }
        if (!await valid(temp)) {
          throw const FormatException('Package verification failed');
        }
        await temp.rename(package.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    }
  }
}
