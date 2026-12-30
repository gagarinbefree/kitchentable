import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import 'video_calls.dart';

class VideoPage extends StatelessWidget {
  const VideoPage({
    super.key,
    required this.controller,
    required this.call,
    required this.name,
    this.avatar,
    this.names = const {},
  });
  final VideoController controller;
  final VideoSession call;
  final String name;
  final Widget? avatar;
  final Map<int?, String> names;

  Widget _group(BuildContext context) {
    final theme = Theme.of(context);
    if (call.participants.isEmpty) {
      final incoming = call.phase == VideoPhase.incoming;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.groups_outlined, size: 48),
              const SizedBox(height: 12),
              Text(
                incoming
                    ? 'Входящий групповой видеозвонок'
                    : call.phase == VideoPhase.outgoing
                    ? 'Вызываем участников…'
                    : 'Подключение…',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge,
              ),
              if (incoming)
                Text(
                  names[call.peer] ?? 'Абонент ${call.peer}',
                  textAlign: TextAlign.center,
                ),
            ],
          ),
        ),
      );
    }
    final tiles = <int?>[...call.participants, null];
    return LayoutBuilder(
      builder: (context, size) {
        final wide = size.maxWidth > size.maxHeight;
        final columns = tiles.length == 2
            ? (wide ? 2 : 1)
            : tiles.length <= 4
            ? 2
            : (size.maxWidth ~/ 180).clamp(2, wide ? 5 : 3);
        final rows = (tiles.length / columns).ceil();
        final height = ((size.maxHeight - 4 * (rows - 1)) / rows).clamp(
          112.0,
          double.infinity,
        );
        return GridView.count(
          padding: EdgeInsets.zero,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          crossAxisCount: columns,
          mainAxisExtent: height,
          children: [for (final n in tiles) _tile(theme, n)],
        );
      },
    );
  }

  Widget _tile(ThemeData theme, int? number) {
    final renderer = number == null ? call.local : call.rendererFor(number);
    final label = number == null ? 'Вы' : names[number] ?? 'Абонент $number';
    return ColoredBox(
      key: ValueKey(number),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (renderer?.srcObject != null)
            RTCVideoView(
              renderer!,
              mirror: number == null && call.frontCamera,
              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
            )
          else
            Center(
              child: Icon(
                number != null && call.failed(number)
                    ? Icons.videocam_off
                    : Icons.person_outline,
                size: 36,
              ),
            ),
          Positioned(
            left: 6,
            right: 6,
            bottom: 6,
            child: Align(
              alignment: Alignment.centerLeft,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  child: Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: Colors.white,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final local = call.local;
      final remote = call.remote;
      final incoming = call.phase == VideoPhase.incoming;
      final audio = call.capture?.getAudioTracks().firstOrNull;
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?avatar,
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: call.groupTitle != null
                    ? _group(context)
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          if (call.voice)
                            Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircleAvatar(
                                    radius: 44,
                                    child: Icon(
                                      incoming
                                          ? Icons.call_received
                                          : Icons.call,
                                      size: 40,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  Text(
                                    incoming
                                        ? 'Входящий голосовой звонок'
                                        : 'Голосовой звонок',
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge,
                                  ),
                                  const SizedBox(height: 8),
                                  if (!incoming)
                                    Text(switch (call.phase) {
                                      VideoPhase.connecting => 'Подключение…',
                                      VideoPhase.connected => 'На связи',
                                      _ => 'Вызываем…',
                                    }),
                                ],
                              ),
                            )
                          else if (remote?.srcObject != null)
                            RTCVideoView(
                              remote!,
                              objectFit: RTCVideoViewObjectFit
                                  .RTCVideoViewObjectFitContain,
                            )
                          else
                            Center(
                              child: Text(switch (call.phase) {
                                VideoPhase.incoming => 'Входящий видеозвонок',
                                VideoPhase.outgoing => 'Вызываем…',
                                VideoPhase.connecting => 'Подключение…',
                                VideoPhase.connected => 'На связи',
                              }, style: Theme.of(context).textTheme.titleLarge),
                            ),
                          if (!call.voice && local?.srcObject != null)
                            Positioned(
                              right: 12,
                              top: 12,
                              width: 100,
                              height: 140,
                              child: RTCVideoView(
                                local!,
                                mirror: call.frontCamera,
                                objectFit: RTCVideoViewObjectFit
                                    .RTCVideoViewObjectFitCover,
                              ),
                            ),
                        ],
                      ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (incoming)
                      FilledButton.icon(
                        onPressed: controller.accept,
                        icon: Icon(call.voice ? Icons.call : Icons.videocam),
                        label: const Text('Принять'),
                      ),
                    if (call.voice && !kIsWeb && audio != null)
                      IconButton(
                        tooltip: call.speaker
                            ? 'Выключить громкую связь'
                            : 'Включить громкую связь',
                        icon: Icon(
                          call.speaker ? Icons.volume_up : Icons.volume_down,
                        ),
                        onPressed: () async {
                          if (!await controller.toggleSpeaker() &&
                              context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Не удалось переключить динамик'),
                              ),
                            );
                          }
                        },
                      ),
                    if (call.canSwitchCamera)
                      IconButton(
                        tooltip: 'Переключить камеру',
                        icon: const Icon(Icons.cameraswitch_outlined),
                        onPressed: call.switchingCamera
                            ? null
                            : () async {
                                if (!await controller.switchCamera() &&
                                    context.mounted &&
                                    controller.current == call) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Не удалось переключить камеру',
                                      ),
                                    ),
                                  );
                                }
                              },
                      ),
                    if (audio != null)
                      IconButton(
                        tooltip: audio.enabled
                            ? 'Выключить микрофон'
                            : 'Включить микрофон',
                        icon: Icon(audio.enabled ? Icons.mic : Icons.mic_off),
                        onPressed: controller.toggleMicrophone,
                      ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.error,
                        foregroundColor: Theme.of(context).colorScheme.onError,
                      ),
                      onPressed: controller.hangUp,
                      icon: const Icon(Icons.call_end),
                      label: Text(incoming ? 'Отклонить' : 'Завершить'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
