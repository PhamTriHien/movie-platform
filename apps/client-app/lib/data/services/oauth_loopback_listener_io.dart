import 'dart:async';
import 'dart:convert';
import 'dart:io';

class OAuthLoopbackListener {
  OAuthLoopbackListener._(this._server);

  final HttpServer _server;
  Completer<Uri?>? _completer;
  StreamSubscription<HttpRequest>? _subscription;
  Timer? _timeoutTimer;
  bool _closed = false;

  static Future<OAuthLoopbackListener> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return OAuthLoopbackListener._(server);
  }

  Uri get callbackUri =>
      Uri.parse('http://127.0.0.1:${_server.port}/auth/callback');

  Future<Uri?> waitForCallback({
    Duration timeout = const Duration(minutes: 3),
  }) {
    if (_closed) {
      return Future<Uri?>.value(null);
    }
    final existing = _completer;
    if (existing != null) {
      return existing.future;
    }

    final completer = Completer<Uri?>();
    _completer = completer;

    _timeoutTimer = Timer(timeout, () {
      unawaited(_finish(null, force: true));
    });

    _subscription = _server.listen(
      (request) {
        unawaited(_handleRequest(request));
      },
      onError: (_) {
        unawaited(_finish(null, force: true));
      },
      onDone: () {
        unawaited(_finish(null, force: false));
      },
    );

    return completer.future;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (_closed || (_completer?.isCompleted ?? true)) {
        request.response.statusCode = HttpStatus.notFound;
        request.response.headers.set(HttpHeaders.connectionHeader, 'close');
        await request.response.close();
        return;
      }

      if (request.uri.path != '/auth/callback') {
        request.response.statusCode = HttpStatus.notFound;
        request.response.headers.set(HttpHeaders.connectionHeader, 'close');
        await request.response.close();
        return;
      }

      final hasError = request.uri.queryParameters.containsKey('error') ||
          request.uri.queryParameters.containsKey('error_description');
      final titleText =
          hasError ? 'Xác thực không thành công' : 'Đăng nhập thành công';
      final bodyText = hasError
          ? 'Vui lòng đóng tab này và quay lại ứng dụng để xem chi tiết.'
          : 'Bạn có thể đóng tab trình duyệt này và quay lại ứng dụng.';

      final html = '''<!doctype html>
<html lang="vi">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>$titleText</title>
  <style>
    body {
      margin: 0;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #0B0F17;
      color: #F8FAFC;
      font-family: system-ui, -apple-system, BlinkMacSystemFont, sans-serif;
      padding: 24px;
      text-align: center;
    }
    .card {
      max-width: 420px;
      background: #131724;
      border: 1px solid rgba(255, 255, 255, 0.08);
      border-radius: 12px;
      padding: 28px 24px;
    }
    h1 {
      margin: 0 0 10px;
      font-size: 20px;
      color: ${hasError ? '#F87171' : '#EAB308'};
    }
    p {
      margin: 0;
      font-size: 14px;
      line-height: 1.5;
      color: #94A3B8;
    }
  </style>
</head>
<body>
  <div class="card">
    <h1>$titleText</h1>
    <p>$bodyText</p>
  </div>
</body>
</html>''';

      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.html;
      request.response.headers.set(HttpHeaders.connectionHeader, 'close');
      request.response.add(utf8.encode(html));
      await request.response.flush();
      await request.response.close();

      await _finish(request.uri, force: false);
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
      await _finish(null, force: true);
    }
  }

  Future<void> cancel() => _finish(null, force: true);

  Future<void> _finish(Uri? result, {required bool force}) async {
    if (_closed && !force) {
      return;
    }
    _closed = true;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;

    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }

    final completer = _completer;
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }

    try {
      await _server.close(force: force);
    } catch (_) {}
  }
}
