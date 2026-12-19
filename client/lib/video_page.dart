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
  });
  final VideoController controller;
  final VideoSession call;
  final String name;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final local = call.local;
      final remote = call.remote;
      final incoming = call.phase == VideoPhase.incoming;
      final audio = call.capture?.getAudioTracks().firstOrNull;
      return Scaffold(
        appBar: AppBar(automaticallyImplyLeading: false, title: Text(name)),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Stack(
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
                                incoming ? Icons.call_received : Icons.call,
                                size: 40,
                              ),
                            ),
                            const SizedBox(height: 20),
                            Text(
                              incoming
                                  ? 'Входящий голосовой звонок'
                                  : 'Голосовой звонок',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleLarge,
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
                        objectFit:
                            RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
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
                          mirror: true,
                          objectFit:
                              RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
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
