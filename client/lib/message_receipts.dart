import 'dart:async';

import 'room_transport.dart';

// Coalesce acknowledgements while reading a page of history or scrolling a chat.
class ReceiptWriter {
  ReceiptWriter(this.write);
  final Future<void> Function(Message, ReceiptKind) write;
  final _pending = <(int, ReceiptKind), Message>{};
  final _confirmed = <(int, ReceiptKind), int>{};
  Timer? _timer;
  bool _busy = false;
  bool _closed = false;

  void advance(Message message, ReceiptKind kind) {
    final key = (message.sender, kind);
    if (message.id <= (_pending[key]?.id ?? _confirmed[key] ?? 0)) return;
    _pending[key] = message;
    if (!_busy) _timer ??= Timer(Duration.zero, _flush);
  }

  Future<void> _flush() async {
    _timer = null;
    _busy = true;
    var failed = false;
    for (final entry in _pending.entries.toList()) {
      if (_closed) return;
      try {
        await write(entry.value, entry.key.$2);
        _confirmed[entry.key] = entry.value.id;
        if (_pending[entry.key]?.id == entry.value.id) {
          _pending.remove(entry.key);
        }
      } on Exception {
        failed = true;
      }
    }
    _busy = false;
    if (!_closed && _pending.isNotEmpty) {
      _timer = Timer(
        failed ? const Duration(seconds: 5) : Duration.zero,
        _flush,
      );
    }
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
  }
}
