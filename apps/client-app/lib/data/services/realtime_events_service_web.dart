import 'dart:async';
import 'dart:js_interop';

import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

typedef RealtimeSseFrameCallback = void Function(
  String eventType,
  String rawData, {
  String? eventId,
});

class RealtimeSseConnection {
  RealtimeSseConnection({
    required this._close,
    required this._isClosed,
  });

  final Future<void> Function() _close;
  final bool Function() _isClosed;

  bool get isClosed => _isClosed();

  Future<void> close() => _close();
}

Future<RealtimeSseConnection> openRealtimeSseConnection({
  required Uri uri,
  required String accessToken,
  String? lastEventId,
  required void Function() onConnected,
  required RealtimeSseFrameCallback onEvent,
  required void Function(Object? error) onDisconnected,
  http.Client Function()? httpClientFactory,
  void Function(Future<void> Function() abort)? onRegisterAbort,
  Duration connectTimeout = const Duration(seconds: 15),
}) async {
  var closed = false;
  web.EventSource? source;
  final listeners = <({String type, web.EventListener listener})>[];

  Future<void> closeConnection() async {
    if (closed) return;
    closed = true;
    final active = source;
    source = null;
    if (active != null) {
      for (final entry in listeners) {
        try {
          active.removeEventListener(entry.type, entry.listener);
        } catch (_) {}
      }
      listeners.clear();
      try {
        active.close();
      } catch (_) {}
    }
  }

  onRegisterAbort?.call(closeConnection);

  try {
    final es = web.EventSource(uri.toString());
    source = es;

    void addListener(String type, web.EventListener listener) {
      es.addEventListener(type, listener);
      listeners.add((type: type, listener: listener));
    }

    addListener(
      'open',
      ((web.Event _) {
        if (!closed) {
          onConnected();
        }
      }).toJS,
    );

    addListener(
      'error',
      ((web.Event _) {
        if (closed) return;
        unawaited(closeConnection());
        onDisconnected(null);
      }).toJS,
    );

    for (final eventName in const [
      'connected',
      'notification',
      'sync_invalidated',
      'playback_handoff',
      'remote_command',
      'device_playback_state',
      'remote_command_ack',
      'message',
    ]) {
      addListener(
        eventName,
        ((web.Event event) {
          if (closed) return;
          final msg = event as web.MessageEvent;
          final raw = msg.data?.dartify()?.toString() ?? '';
          final rawId = msg.lastEventId.trim();
          if (raw.isNotEmpty) {
            onEvent(
              eventName,
              raw,
              eventId: rawId.isNotEmpty ? rawId : null,
            );
          }
        }).toJS,
      );
    }
  } catch (err) {
    if (!closed) {
      await closeConnection();
      onDisconnected(err);
    }
  }

  return RealtimeSseConnection(
    close: closeConnection,
    isClosed: () => closed,
  );
}
