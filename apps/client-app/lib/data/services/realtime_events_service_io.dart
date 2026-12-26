import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

typedef RealtimeSseFrameCallback = void Function(
  String eventType,
  String rawData,
);

class RealtimeSseConnection {
  RealtimeSseConnection({required this._close});

  final Future<void> Function() _close;

  Future<void> close() => _close();
}

Future<RealtimeSseConnection> openRealtimeSseConnection({
  required Uri uri,
  required String accessToken,
  required void Function() onConnected,
  required RealtimeSseFrameCallback onEvent,
  required void Function(Object? error) onDisconnected,
  http.Client Function()? httpClientFactory,
}) async {
  final client = httpClientFactory?.call() ?? http.Client();
  var closed = false;
  StreamSubscription<String>? lineSub;

  Future<void> closeConnection() async {
    if (closed) return;
    closed = true;
    await lineSub?.cancel();
    lineSub = null;
    client.close();
  }

  try {
    final request = http.Request('GET', uri);
    request.headers['Accept'] = 'text/event-stream';
    request.headers['Cache-Control'] = 'no-cache';
    if (accessToken.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $accessToken';
    }

    final response = await client.send(request);
    if (closed) {
      client.close();
      return RealtimeSseConnection(close: closeConnection);
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      closed = true;
      client.close();
      onDisconnected(StateError('SSE HTTP ${response.statusCode}'));
      return RealtimeSseConnection(close: closeConnection);
    }

    onConnected();

    var currentEvent = 'message';
    final dataLines = <String>[];

    void flushFrame() {
      if (dataLines.isEmpty) {
        currentEvent = 'message';
        return;
      }
      final payload = dataLines.join('\n');
      final eventName = currentEvent.isEmpty ? 'message' : currentEvent;
      dataLines.clear();
      currentEvent = 'message';
      if (!closed) {
        onEvent(eventName, payload);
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

  return RealtimeSseConnection(close: closeConnection);
}
