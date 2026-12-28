import 'package:cloud_firestore/cloud_firestore.dart';

import 'chat_file.dart';
import 'room_transport.dart';

Message firebaseMessage(Map<String, dynamic> data, {String? documentId}) {
  final id = data['id'];
  final sender = data['sender'];
  final recipient = data['recipient'];
  final body = data['body'];
  final sentAt = data['sentAt'];
  if (id is! int ||
      id <= 0 ||
      sender is! int ||
      sender <= 0 ||
      recipient is! int ||
      recipient <= 0 ||
      body is! String ||
      sentAt is! Timestamp) {
    throw const FormatException('Invalid Firebase message');
  }
  return Message(
    id,
    sender,
    body,
    sentAt.toDate().toLocal(),
    recipient: recipient,
    review:
        recipient == administratorNumber && data['kind'] == 'contactApproval'
        ? ContactReview(
            data['approvalId'] as String,
            data['requesterLabel'] as String,
            data['targetLabel'] as String,
            data['status'] as String,
            (data['expiresAt'] as Timestamp).toDate(),
          )
        : null,
    token: data['token'] as String?,
    photoId: data['photoId'] as String?,
    file: ChatFile.parse(data),
    linkId: data['linkId'] as String?,
    roundSeconds: data['roundSeconds'] as int?,
    voiceSeconds: data['voiceSeconds'] as int?,
    replyTo: data['replyTo'] as String?,
    documentId: documentId,
    revision: data['revision'] as int? ?? 0,
    encrypted:
        data.containsKey('cipher') ||
        (data['linkId'] != null && data['linkEncrypted'] != false),
  );
}

bool sameMessages(List<Message> first, List<Message> second) {
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    final a = first[i];
    final b = second[i];
    if (a.id != b.id ||
        a.sender != b.sender ||
        a.recipient != b.recipient ||
        a.text != b.text ||
        a.revision != b.revision ||
        a.linkId != b.linkId ||
        a.replyTo != b.replyTo ||
        !a.time.isAtSameMomentAs(b.time)) {
      return false;
    }
  }
  return true;
}
