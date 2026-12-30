import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'localization.dart';

const _helper = 'KitchenTable.Apply.exe';

// Windows keeps the running helper locked until after the new app starts.
// Only remove its known markers. Never delete backups or unrelated files.
Future<void> cleanCompletedUpdates() async {
  await Future<void>.delayed(const Duration(seconds: 5));
  try {
    final app = File(Platform.resolvedExecutable).parent;
    await for (final entry in app.list(followLinks: false)) {
      if (entry is! Directory ||
          !entry.path.startsWith(
            '${app.path}${Platform.pathSeparator}.kt-update-',
          )) {
        continue;
      }
      if (!await File('${entry.path}/done').exists() ||
          await Directory('${entry.path}/old').exists()) {
        continue;
      }
      for (final name in [
        _helper,
        'install',
        'ready',
        'failed',
        'cancel',
        'done',
      ]) {
        final marker = File('${entry.path}/$name');
        if (await marker.exists()) await marker.delete();
      }
      await entry.delete();
    }
  } on FileSystemException {
    // Another instance may still be closing.
  }
}

Future<String> installWindowsUpdate(
  String version,
  String digest,
  Future<void> Function(File) download,
  bool Function() active,
  Future<void> Function() close,
) async {
  final app = File(Platform.resolvedExecutable).parent;
  final helper = File('${app.path}/$_helper');
  if (!await helper.exists()) {
    throw PlatformException(
      code: 'missing',
      message: strings.extractTheEntireKitchentableArchiveAndTryInstalling,
    );
  }
  late final Directory stage;
  try {
    stage = await app.createTemp('.kt-update-');
    await helper.copy('${stage.path}/$_helper');
  } on FileSystemException {
    throw PlatformException(
      code: 'write',
      message: strings.noWriteAccessMoveTheKitchentableFolderTo,
    );
  }
  var handedOff = false;
  try {
    await download(File('${stage.path}/package.zip'));
    if (!active()) return 'cancelled';
    // The helper runs outside the files it replaces. It rechecks the ZIP and
    // stages the new binaries before the current window can be closed.
    await Process.start(
      '${stage.path}/$_helper',
      ['$pid', version, digest],
      workingDirectory: stage.path,
      environment: {'KITCHENTABLE_LANGUAGE': strings.localeName},
      mode: ProcessStartMode.detached,
    );
    final timer = Stopwatch()..start();
    final ready = File('${stage.path}/ready');
    while (!await ready.exists()) {
      if (!active()) return 'cancelled';
      if (await File('${stage.path}/failed').exists() ||
          timer.elapsed > const Duration(minutes: 2)) {
        throw PlatformException(
          code: 'prepare',
          message: strings.couldNotPrepareTheUpdateCheckYourStorage,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (!active()) return 'cancelled';
    await File('${stage.path}/install').create(exclusive: true);
    handedOff = true;
    await close();
    return 'installer';
  } finally {
    if (!handedOff) {
      try {
        await File('${stage.path}/cancel').create();
        await stage.delete(recursive: true);
      } on FileSystemException {
        // The helper may still hold the archive until it sees cancellation.
      }
    }
  }
}
