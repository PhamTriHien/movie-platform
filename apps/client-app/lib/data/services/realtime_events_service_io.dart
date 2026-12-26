import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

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
  final client = httpClientFactory?.call() ?? http.Client();
  var closed = false;
  StreamSubscription<String>? lineSub;

  Future<void> closeConnection() async {
    if (closed) return;
    closed = true;
    final sub = lineSub;
    lineSub = null;
    try {
      await sub?.cancel();
    } catch (_) {}
    try {
      client.close();
    } catch (_) {}
  }

  onRegisterAbort?.call(closeConnection);

  try {
    final request = http.Request('GET', uri);
    request.headers['Accept'] = 'text/event-stream';
    request.headers['Cache-Control'] = 'no-cache';
    if (accessToken.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $accessToken';
    }
    if (lastEventId != null && lastEventId.isNotEmpty) {
      request.headers['Last-Event-ID'] = lastEventId;
    }

    final response = await client.send(request).timeout(connectTimeout);
    if (closed) {
      try {
        client.close();
      } catch (_) {}
      return RealtimeSseConnection(
        close: closeConnection,
        isClosed: () => closed,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      closed = true;
      try {
        client.close();
      } catch (_) {}
      onDisconnected(StateError('SSE HTTP ${response.statusCode}'));
      return RealtimeSseConnection(
        close: closeConnection,
        isClosed: () => closed,
      );
    }

    onConnected();

    var currentEvent = 'message';
    String? currentEventId;
    final dataLines = <String>[];

    void flushFrame() {
      final eventId = currentEventId;
      if (dataLines.isEmpty) {
        currentEvent = 'message';
        currentEventId = null;
        return;
      }
      final payload = dataLines.join('\n');
      final eventName = currentEvent.isEmpty ? 'message' : currentEvent;
      dataLines.clear();
      currentEvent = 'message';
      currentEventId = null;
      if (!closed) {
        onEvent(eventName, payload, eventId: eventId);
      }
    }

    lineSub = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) {
        if (closed) return;
        if (line.isEmpty) {
          flushFrame();
          return;
        }
        if (line.startsWith(':')) {
          return;
        }
        if (line.startsWith('id:')) {
          final rawId = line.substring(3);
          final parsedId =
              (rawId.startsWith(' ') ? rawId.substring(1) : rawId).trim();
          if (!parsedId.contains('\u0000')) {
            currentEventId = parsedId.isEmpty ? null : parsedId;
          }
          return;
        }
        if (line.startsWith('event:')) {
          final parsed = line.substring(6).trim();
          currentEvent = parsed.isEmpty ? 'message' : parsed;
          return;
        }
        if (line.startsWith('data:')) {
          final raw = line.substring(5);
          dataLines.add(raw.startsWith(' ') ? raw.substring(1) : raw);
        }
      },
      onError: (Object err, StackTrace _) {
        if (closed) return;
        closed = true;
        client.close();
        onDisconnected(err);
      },
      onDone: () {
        if (closed) return;
        flushFrame();
        closed = true;
        client.close();
        onDisconnected(null);
      },
      cancelOnError: true,
    );
  } catch (err) {
    if (!closed) {
      closed = true;
      client.close();
      onDisconnected(err);
    }
  }

  return RealtimeSseConnection(
    close: closeConnection,
    isClosed: () => closed,
  );
}
