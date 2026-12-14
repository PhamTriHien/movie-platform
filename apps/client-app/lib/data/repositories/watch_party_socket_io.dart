import 'dart:async';
import 'dart:io';

class WatchPartySocketConnection {
  WatchPartySocketConnection._(this._ws);

  final WebSocket _ws;

  static Future<WatchPartySocketConnection> connect(Uri uri) async {
    final ws = await WebSocket.connect(uri.toString());
    return WatchPartySocketConnection._(ws);
  }

  bool get isOpen => _ws.readyState == WebSocket.open;

  StreamSubscription<dynamic> listen(
    void Function(String data) onData, {
    void Function(Object error)? onError,
    void Function()? onDone,
  }) {
    return _ws.listen(
      (raw) => onData(raw.toString()),
      onError: onError,
      onDone: onDone,
    );
  }

  void send(String text) {
    if (isOpen) {
      _ws.add(text);
    }
  }

  Future<void> close() async {
    try {
      await _ws.close();
    } catch (_) {}
  }
}
