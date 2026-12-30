import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'localization.dart';
import 'chat.dart';
import 'offline.dart';
import 'firebase_transport.dart';
import 'room_transport.dart';

const ringWindow = Duration(seconds: 45);

class CallEntry implements ChatEntry {
  const CallEntry(this.time, this.outgoing, this._result, {this.voice = false});
  final bool voice;
  @override
  final DateTime time;
  final bool outgoing;
  final String _result;
  // Older caches contain the localized status, or a numeric call duration.
  String get result {
    for (final labels in [russianStrings, englishStrings]) {
      if (_result == labels.noAnswer) return strings.noAnswer;
      if (_result == labels.missed) return strings.missed;
      if (_result == labels.declined) return strings.declined;
      if (_result == labels.answered) return strings.answered;
    }
    return _result;
  }

  String get label =>
      '${outgoing ? strings.outgoing : strings.incoming} ${voice ? strings.voiceCall : strings.call} · $result';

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
        outgoing ? strings.noAnswer : strings.missed,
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
      result = strings.declined;
    } else if (data['acceptedAt'] != null) {
      result = strings.answered;
    } else {
      result = outgoing ? strings.noAnswer : strings.missed;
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

final lastCallsProvider = Provider.autoDispose.family<Map<int, CallEntry>, int>(
  (ref, owner) {
    final latest = <int, CallEntry>{};
    for (final outgoing in [false, true]) {
      final calls = ref
          .watch(callActivityProvider((owner: owner, outgoing: outgoing)))
          .value;
      if (calls == null) continue;
      for (final conversation in calls.entries) {
        for (final call in conversation.value) {
          final previous = latest[conversation.key];
          if (previous == null || call.time.isAfter(previous.time)) {
            latest[conversation.key] = call;
          }
        }
      }
    }
    return latest;
  },
);

final callHistoryProvider = Provider.autoDispose
    .family<AsyncValue<List<CallEntry>>, CallDirection>((ref, direction) {
      return ref
          .watch(
            callActivityProvider((
              owner: direction.owner,
              outgoing: direction.outgoing,
            )),
          )
          .whenData((calls) => calls[direction.peer] ?? const <CallEntry>[]);
    });

// Share one listener per direction across the inbox and the open conversation.
final callActivityProvider = StreamProvider.autoDispose
    .family<Map<int, List<CallEntry>>, ({int owner, bool outgoing})>((
      ref,
      direction,
    ) {
      final transport = ref.watch(directTransportProvider);
      if (transport is! FirebaseDirect) return Stream.value({});
      final archive = ref.watch(offlineProvider);
      final outgoing = direction.outgoing;
      if (ref.watch(directChatProvider.select((s) => s.connection)) !=
          Connection.online) {
        final saved = <int, List<CallEntry>>{};
        if (archive?.initial?.number == direction.owner) {
          for (final item in archive!.extra.entries) {
            if (!item.key.startsWith('calls-') ||
                !item.key.endsWith('-$outgoing')) {
              continue;
            }
            final peer = int.tryParse(item.key.split('-')[1]);
            if (peer == null) continue;
            saved[peer] = [
              for (final row in item.value as List)
                CallEntry(
                  DateTime.fromMillisecondsSinceEpoch(row[0]),
                  outgoing,
                  row[1],
                  voice: row[2],
                ),
            ];
          }
        }
        return Stream.value(saved);
      }
      final calls = FirebaseFirestore.instance
          .collection('calls')
          .where(outgoing ? 'caller' : 'callee', isEqualTo: direction.owner);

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
                  final entries = <int, List<CallEntry>>{};
                  for (final data in records) {
                    final entry = CallEntry.fromData(
                      data,
                      direction.owner,
                      now,
                    );
                    if (entry != null) {
                      final peer = data[outgoing ? 'callee' : 'caller'] as int;
                      (entries[peer] ??= []).add(entry);
                    } else if (data['state'] == 'ringing' &&
                        data['createdAt'] is Timestamp) {
                      final deadline = (data['createdAt'] as Timestamp)
                          .toDate()
                          .add(ringWindow);
                      if (deadline.isAfter(now) &&
                          (earliest == null || deadline.isBefore(earliest))) {
                        earliest = deadline;
                      }
                    }
                  }
                  for (final calls in entries.entries) {
                    archive?.remember(
                      direction.owner,
                      'calls-${calls.key}-$outgoing',
                      [
                        for (final e in calls.value)
                          [e.time.millisecondsSinceEpoch, e.result, e.voice],
                      ],
                    );
                  }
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
