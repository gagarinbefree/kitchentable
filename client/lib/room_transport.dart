import 'package:flutter/foundation.dart';

import 'chat_file.dart';
import 'localization.dart';

const administratorNumber = 100001;
const initialAdministratorName = 'Юра Админ';

class ChangeRejected implements Exception {
  const ChangeRejected();
}

class SubscriberBanned implements Exception {
  const SubscriberBanned();
}

abstract interface class AdministratorAccess {
  Future<String> administratorName();
  Future<bool> moderation(int number, {bool? banned});
}

const chatServer = String.fromEnvironment(
  'CHAT_SERVER',
  defaultValue: kIsWeb ? '' : 'http://192.168.31.84:8787',
);

abstract interface class ChatEntry {
  DateTime get time;
}

class Message implements ChatEntry {
  const Message(
    this.id,
    this.sender,
    this.text,
    this.time, {
    required this.recipient,
    this.token,
    this.photoId,
    this.file,
    this.linkId,
    this.roundSeconds,
    this.voiceSeconds,
    this.replyTo,
    this.documentId,
    this.revision = 0,
    this.encrypted = false,
    this.review,
  });
  factory Message.fromJson(Map<String, dynamic> json) => Message(
    json['id'] as int,
    json['sender'] as int,
    json['body'] as String,
    DateTime.parse(json['sentAt'] as String).toLocal(),
    recipient: json['recipient'] as int,
    token: json['token'] as String?,
    replyTo: json['replyTo'] as String?,
  );
  final String? token;
  final String? photoId;
  final ChatFile? file;
  final String? linkId;
  final int? roundSeconds;
  final int? voiceSeconds;
  final String? replyTo;
  final String? documentId;
  final int revision;
  final bool encrypted;
  final ContactReview? review;
  String get messageKey => documentId ?? '$id';
  final int recipient;
  final int id;
  final int sender;
  final String text;
  @override
  final DateTime time;
}

// The server sends Russian placeholder text to legacy clients. Require
// matching metadata before translating it, so typed messages stay verbatim.
String attachmentLabel(
  String body, {
  String? photoId,
  String? linkId,
  int? roundSeconds,
  int? voiceSeconds,
  ChatFile? file,
}) {
  if (linkId != null && body == russianStrings.labelLinkDetail) {
    return strings.labelLinkDetail;
  }
  if (photoId == null) return body;
  if (file != null && body == russianStrings.labelFile) {
    return strings.labelFile;
  }
  if (voiceSeconds != null && body == russianStrings.voiceMessage) {
    return strings.voiceMessage;
  }
  if (roundSeconds != null && body == russianStrings.videoMessage) {
    return strings.videoMessage;
  }
  return body == russianStrings.photo ? strings.photo : body;
}

extension MessageDisplay on Message {
  String get displayText => review != null
      ? strings.contactRequest
      : attachmentLabel(
          text,
          photoId: photoId,
          linkId: linkId,
          roundSeconds: roundSeconds,
          voiceSeconds: voiceSeconds,
          file: file,
        );
}

enum ReceiptKind { delivered, read }

enum MessageStatus { sending, sent, delivered, read, failed }

class ReceiptProgress {
  const ReceiptProgress({this.delivered = 0, this.read = 0});
  final int delivered;
  final int read;

  MessageStatus status(int id) {
    if (id == 0) return MessageStatus.sending;
    if (id <= read) return MessageStatus.read;
    if (id <= delivered) return MessageStatus.delivered;
    return MessageStatus.sent;
  }
}

class ContactApproval {
  const ContactApproval(this.id, this.peer, this.status, this.expiresAt);
  final String id;
  final int peer;
  final String status;
  final DateTime expiresAt;
  ContactApproval get expired =>
      ContactApproval(id, peer, 'expired', expiresAt);
}

class ContactReview {
  const ContactReview(
    this.id,
    this.requester,
    this.target,
    this.status,
    this.expiresAt,
  );
  final String id;
  final String requester;
  final String target;
  final String status;
  final DateTime expiresAt;
}

typedef ContactDirectory = ({List<int> peers, Map<int, String> groupNames});

class MessageRemovals {
  const MessageRemovals({
    this.direct = const {},
    this.photos = const {},
    this.groups = const {},
    this.edits = const {},
    this.reactions = const {},
  });
  final Set<int> direct;
  final Set<String> photos;
  final Map<String, Object> groups;
  final Map<int, int> edits;
  final Map<int, int> reactions;
}

// Reapply a single user's action to the latest shared order. Do not replace
// unrelated pins added by another device while this one was offline.
class PinChange {
  const PinChange(this.key, this.pinned, {this.before});
  final String key;
  final bool pinned;
  final String? before;

  List<String> apply(List<String> previous) {
    final next = [...previous]..remove(key);
    if (pinned) {
      final index = before == null ? -1 : next.indexOf(before!);
      next.insert(index < 0 ? next.length : index, key);
    }
    return next;
  }
}

abstract interface class DirectTransport {
  Future<Message?> reread(String documentId);
  Stream<MessageRemovals> watchRemovals(int owner);
  Future<void> deleteMessage(String id, {String? group});
  Future<void> react(String id, int vote, {String? group});
  Stream<ReceiptProgress> watchReceipts(int owner, int peer);
  Future<void> acknowledge(Message message, ReceiptKind kind);
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose);
  Future<List<Message>> history(int after);
  Future<void> close();
  Future<int> myNumber();
  Future<ContactDirectory> contacts();
  Future<String> createInvite();
  Future<ContactApproval> requestApproval(String token);
  Future<ContactApproval> requestNumberApproval(int peer);
  Future<void> decideApproval(String id, bool approve);
  Future<void> shareContactProfile(String name);
  Stream<ContactApproval?> watchApproval(int owner);
  Stream<Map<String, int>> hiddenChats(int owner);
  Stream<List<String>> watchPins(int owner);
  Future<void> changePin(PinChange change);
  Stream<List<int>> legacyHiddenContacts(int owner);
  Future<void> restoreLegacyContact(int peer);
  Future<void> hideChat(String key);
  Future<void> restoreChat(String key, int hiddenAt);
  Future<int> sendTo(int number, String token, String text, {String? replyTo});
}

class GroupVideoTooLarge implements Exception {
  const GroupVideoTooLarge();
}

abstract interface class VideoWire {
  set onVideo(void Function(Map<String, dynamic>)? listener);
  Future<Object?> video(String method, List<Object> args);
}
