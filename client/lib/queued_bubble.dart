import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'message_bubble.dart';
import 'outbox.dart';
import 'room_transport.dart';

class QueuedBubble extends ConsumerWidget {
  const QueuedBubble(
    this.job,
    this.owner,
    this.author,
    this.quote, {
    super.key,
  });
  final QueuedMessage job;
  final int owner;
  final String author;
  final Widget? quote;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = job.failure;
    return MessageBubble(
      author: author,
      mine: true,
      text: job.body,
      time: job.time,
      quote: quote,
      photoId: job.media ? job.id : null,
      linkId: job.link ? job.id : null,
      voiceSeconds: job.voice,
      roundSeconds: job.round,
      file: job.file,
      status: error != null
          ? MessageStatus.failed
          : job.sent
          ? MessageStatus.sent
          : MessageStatus.sending,
      onDelete: job.sent || job.sending
          ? null
          : () => ref.read(outboxProvider(owner).notifier).cancel(job),
      reactions: error == null ? null : Text(error),
    );
  }
}
