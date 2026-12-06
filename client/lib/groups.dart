import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat.dart';
import 'firebase_transport.dart';

class GroupEntry {
  const GroupEntry(this.id, {this.inviter, this.invitedAt});
  final String id;
  final int? inviter;
  final DateTime? invitedAt;
}

// Two contact reads per guest, plus group and membership checks in one commit.
const maxInitialGuests = 8;
bool validGroupName(String name) =>
    name.trim().isNotEmpty && utf8.encode(name.trim()).length <= 256;

abstract interface class GroupStore {
  String newId();
  Stream<List<GroupEntry>> entries();
  Stream<String> title(String id);
  Stream<Map<int, String>> members(String id);
  Future<void> create(String id, String title, List<int> guests, String name);
  Future<void> respond(GroupEntry invitation, {String? name});
}

final groupStoreProvider = Provider<GroupStore?>((ref) {
  final number = ref.watch(
    directChatProvider.select(
      (s) => s.connection == Connection.online ? s.number : null,
    ),
  );
  final transport = ref.watch(directTransportProvider);
  return number != null && transport is FirebaseDirect
      ? FirebaseGroups(transport.database, number)
      : null;
});
final groupEntriesProvider = StreamProvider.autoDispose<List<GroupEntry>>(
  (ref) => ref.watch(groupStoreProvider)?.entries() ?? Stream.value(const []),
);
final groupTitleProvider = StreamProvider.autoDispose.family<String, String>(
  (ref, id) => ref.watch(groupStoreProvider)?.title(id) ?? const Stream.empty(),
);
final groupRosterProvider = StreamProvider.autoDispose
    .family<Map<int, String>, String>(
      (ref, id) =>
          ref.watch(groupStoreProvider)?.members(id) ?? const Stream.empty(),
    );

class FirebaseGroups implements GroupStore {
  FirebaseGroups(this.database, this.number);
  final FirebaseFirestore database;
  final int number;
  CollectionReference<Map<String, dynamic>> get _groups =>
      database.collection('groups');

  @override
  String newId() => _groups.doc().id;
  @override
  Stream<List<GroupEntry>> entries() => database
      .collectionGroup('groupMembers')
      .where('number', isEqualTo: number)
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.hasPendingWrites)
      .map(
        (s) => [
          for (final d in s.docs)
            GroupEntry(
              d.reference.parent.parent!.id,
              inviter: d.data()['invitedBy'] as int?,
              invitedAt: (d.data()['invitedAt'] as Timestamp?)?.toDate(),
            ),
        ],
      );
  @override
  Stream<String> title(String id) => _groups
      .doc(id)
      .snapshots()
      .where((s) => s.exists)
      .map((s) => s.data()!['title'] as String);
  @override
  Stream<Map<int, String>> members(String id) => _groups
      .doc(id)
      .collection('groupMembers')
      .where('state', isEqualTo: 'active')
      .snapshots()
      .map(
        (s) => {
          for (final d in s.docs)
            d.data()['number'] as int: d.data()['displayName'] as String,
        },
      );

  Map<String, dynamic> _member(String name) => {
    'number': number,
    'state': 'active',
    'displayName': name,
    'joinedAt': FieldValue.serverTimestamp(),
  };

  @override
  Future<void> create(
    String id,
    String title,
    List<int> guests,
    String name,
  ) async {
    if (!validGroupName(title) ||
        !validGroupName(name) ||
        guests.isEmpty ||
        guests.length > maxInitialGuests ||
        guests.toSet().length != guests.length ||
        guests.any((n) => n <= 0 || n == number)) {
      throw const FormatException('Invalid group');
    }
    final group = _groups.doc(id);
    final memberships = group.collection('groupMembers');
    final self = memberships.doc('$number');
    await database.runTransaction((tx) async {
      // A retry with the same generated ID may already have been committed.
      if ((await tx.get(self)).exists) return;
      tx.set(group, {
        'title': title.trim(),
        'owner': number,
        'firstGuest': guests.first,
        'createdAt': FieldValue.serverTimestamp(),
      });
      tx.set(self, _member(name));
      for (final guest in guests) {
        tx.set(memberships.doc('$guest'), {
          'number': guest,
          'state': 'invited',
          'invitedBy': number,
          'invitedAt': FieldValue.serverTimestamp(),
        });
      }
    });
  }

  @override
  Future<void> respond(GroupEntry invitation, {String? name}) async {
    final self = _groups
        .doc(invitation.id)
        .collection('groupMembers')
        .doc('$number');
    await database.runTransaction((tx) async {
      final current = (await tx.get(self)).data();
      if (current == null ||
          current['state'] != 'invited' ||
          current['invitedBy'] != invitation.inviter ||
          (current['invitedAt'] as Timestamp).toDate() !=
              invitation.invitedAt) {
        throw const FormatException('Invitation changed');
      }
      if (name == null) {
        tx.delete(self);
      } else {
        tx.set(self, _member(name));
      }
    });
  }
}
