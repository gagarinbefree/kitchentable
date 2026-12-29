import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat.dart';
import 'offline.dart';
import 'firebase_transport.dart';
import 'room_transport.dart';

const ringWindow = Duration(seconds: 45);

class CallEntry implements ChatEntry {
  const CallEntry(this.time, this.outgoing, this.result, {this.voice = false});
  final bool voice;
  @override
  final DateTime time;
  final bool outgoing;
  final String result;
  String get label =>
      '${outgoing ? 'Исходящий' : 'Входящий'} ${voice ? 'голосовой звонок' : 'звонок'} · $result';

  static CallEntry? fromData(
    Map<String, dynamic> data,
    int owner,
    DateTime now,
  ) {
    if (data['conference'] != null || data['conferenceLink'] == true) {
      return null;
    }
    final outgoing = data['caller'] == owner;
    final created = data['createdAt'];
    if (created is! Timestamp) return null;
    final deadline = created.toDate().add(ringWindow);
    if (data['state'] == 'ringing' && !now.isBefore(deadline)) {
      return CallEntry(
        deadline,
        outgoing,
        outgoing ? 'Без ответа' : 'Пропущен',
        voice: data['voice'] == true,
      );
    }
    final ended = data['endedAt'];
    if (data['state'] != 'ended' || ended is! Timestamp) return null;
    final connected = data['connectedAt'];
    final String result;
    if (connected is Timestamp) {
      final elapsed = ended.toDate().difference(connected.toDate());
      result =
          '${elapsed.inMinutes}:${(elapsed.inSeconds % 60).toString().padLeft(2, '0')}';
    } else if (data['declined'] == true) {
      result = 'Отклонён';
    } else if (data['acceptedAt'] != null) {
      result = 'Принят';
    } else {
      result = outgoing ? 'Без ответа' : 'Пропущен';
    }
    return CallEntry(
      ended.toDate().toLocal(),
      outgoing,
      result,
      voice: data['voice'] == true,
    );
  }
}

typedef CallDirection = ({int owner, int peer, bool outgoing});

final callHistoryProvider = StreamProvider.autoDispose
    .family<List<CallEntry>, CallDirection>((ref, direction) {
      final transport = ref.watch(directTransportProvider);
      if (transport is! FirebaseDirect) return Stream.value([]);
      final archive = ref.watch(offlineProvider);
      final key = 'calls-${direction.peer}-${direction.outgoing}';
      if (ref.watch(directChatProvider.select((s) => s.connection)) !=
          Connection.online) {
        final saved = archive?.extra[key] as List? ?? [];
        return Stream.value([
          for (final row in saved)
            CallEntry(
              DateTime.fromMillisecondsSinceEpoch(row[0]),
              direction.outgoing,
              row[1],
              voice: row[2],
            ),
        ]);
      }
      final calls = FirebaseFirestore.instance
          .collection('calls')
          .where(
            'caller',
            isEqualTo: direction.outgoing ? direction.owner : direction.peer,
          )
          .where(
            'callee',
            isEqualTo: direction.outgoing ? direction.peer : direction.owner,
          );

      return Stream.multi((controller) {
        Timer? expiry;
        final subscription = calls
            .snapshots(includeMetadataChanges: true)
            .listen(
              (snapshot) {
                if (snapshot.metadata.isFromCache) return;
                // Pending server timestamps can be null until Firestore acknowledges the write.
                final records = snapshot.docs
                    .where((doc) => !doc.metadata.hasPendingWrites)
                    .map((doc) => doc.data())
                    .toList();
                void publish() {
                  expiry?.cancel();
                  final now = DateTime.now();
                  DateTime? earliest;
                  final entries = <CallEntry>[];
                  for (final data in records) {
                    final entry = CallEntry.fromData(
                      data,
                      direction.owner,
                      now,
                    );
                    if (entry != null) {
                      entries.add(entry);
                    } else if (data['state'] == 'ringing' &&
                        data['createdAt'] is Timestamp) {
                      final deadline = (data['createdAt'] as Timestamp)
                          .toDate()
                          .add(ringWindow);
                      if (earliest == null || deadline.isBefore(earliest)) {
                        earliest = deadline;
                      }
                    }
                  }
                  archive?.remember(direction.owner, key, [
                    for (final e in entries)
                      [e.time.millisecondsSinceEpoch, e.result, e.voice],
                  ]);
                  controller.add(entries);
                  if (earliest != null) {
                    expiry = Timer(earliest.difference(now), publish);
                  }
                }

                publish();
              },
              onError: controller.addError,
              onDone: controller.close,
            );
        controller.onCancel = () {
          expiry?.cancel();
          return subscription.cancel();
        };
      });
    });
