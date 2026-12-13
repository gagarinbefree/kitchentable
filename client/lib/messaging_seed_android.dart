import 'package:flutter/services.dart';

Future<Uint8List> loadMessagingSeed(String id) async {
  const channel = MethodChannel('kitchentable/messaging-keys');
  final seed = await channel.invokeMethod<Uint8List>('open', id);
  if (seed == null) throw StateError('Missing messaging seed');
  // Flutter exposes platform messages as read-only views. The caller wipes
  // its working copy after deriving the key pair.
  return Uint8List.fromList(seed);
}
