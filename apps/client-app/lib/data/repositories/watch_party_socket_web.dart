import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

class WatchPartySocketConnection {
  WatchPartySocketConnection._(this._ws);

  final web.WebSocket _ws;
  StreamController<String>? _controller;

  static Future<WatchPartySocketConnection> connect(Uri uri) async {
    final ws = web.WebSocket(uri.toString());
    final completer = Completer<WatchPartySocketConnection>();

    void cleanupHandlers() {
      ws.onopen = null;
      ws.onerror = null;
      ws.onclose = null;
    }

    void closeLeakedSocket() {
      cleanupHandlers();
      try {
        ws.close();
      } catch (_) {}
    }

    void handleOpen(web.Event _) {
      cleanupHandlers();
      if (!completer.isCompleted) {
        completer.complete(WatchPartySocketConnection._(ws));
      } else {
        closeLeakedSocket();
      }
    }

    void handleError(web.Event _) {
      closeLeakedSocket();
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Không thể kết nối phòng xem chung.'),
        );
      }
    }

    void handleClose(web.CloseEvent _) {
      closeLeakedSocket();
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Không thể kết nối phòng xem chung.'),
        );
      }
    }

    ws.onopen = handleOpen.toJS;
    ws.onerror = handleError.toJS;
    ws.onclose = handleClose.toJS;

    try {
      return await completer.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          closeLeakedSocket();
          throw TimeoutException(
            'Hết thời gian kết nối phòng xem chung.',
            const Duration(seconds: 12),
          );
        },
      );
    } catch (_) {
      if (!completer.isCompleted) {
        closeLeakedSocket();
      }
      rethrow;
    }
  }

  bool get isOpen => _ws.readyState == web.WebSocket.OPEN;

  StreamSubscription<dynamic> listen(
    void Function(String data) onData, {
    void Function(Object error)? onError,
    void Function()? onDone,
  }) {
    final controller = StreamController<String>.broadcast();
    _controller = controller;

    void handleMessage(web.MessageEvent event) {
      if (controller.isClosed) return;
      final data = event.data;
      controller.add(data?.dartify()?.toString() ?? '');
    }

    void handleError(web.Event _) {
      if (!controller.isClosed) {
        controller.addError(StateError('Mất kết nối phòng xem chung.'));
      }
    }

    void handleClose(web.CloseEvent _) {
      if (!controller.isClosed) {
        controller.close();
      }
    }

    _ws.onmessage = handleMessage.toJS;
    _ws.onerror = handleError.toJS;
    _ws.onclose = handleClose.toJS;

    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
    );
  }

  void send(String text) {
    if (isOpen) {
      _ws.send(text.toJS);
    }
  }

  Future<void> close() async {
    try {
      _ws.onmessage = null;
      _ws.onerror = null;
      _ws.onclose = null;
      _ws.close();
    } catch (_) {}
    final ctrl = _controller;
    _controller = null;
    if (ctrl != null && !ctrl.isClosed) {
      await ctrl.close();
    }
  }
}
