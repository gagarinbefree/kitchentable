import 'package:flutter/foundation.dart';

const chatServer = String.fromEnvironment(
  'CHAT_SERVER',
  defaultValue: 'http://192.168.31.84:8787',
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
  });
  factory Message.fromJson(Map<String, dynamic> json) => Message(
    json['id'] as int,
    json['sender'] as int,
    json['body'] as String,
    DateTime.parse(json['sentAt'] as String).toLocal(),
    recipient: json['recipient'] as int,
  );
  final int recipient;
  final int id;
  final int sender;
  final String text;
  @override
  final DateTime time;
}

abstract interface class DirectTransport {
  Future<void> connect(VoidCallback onMessage, VoidCallback onClose);
  Future<List<Message>> history(int after);
  Future<void> close();
  Future<int> myNumber();
  Future<List<int>> contacts();
  Future<String> createInvite();
  Future<int> previewInvite(String token);
  Future<int> acceptInvite(String token);
  Future<void> hideContact(int peer);
  Future<void> sendTo(int number, String token, String text);
}

abstract interface class VideoWire {
  set onVideo(void Function(Map<String, dynamic>)? listener);
  Future<Object?> video(String method, List<Object> args);
}
