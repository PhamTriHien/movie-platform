import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/user_activity_bus.dart';
import '../../domain/ports/auth_session_port.dart';
import 'realtime_events_service_io.dart'
    if (dart.library.js_interop) 'realtime_events_service_web.dart';

class RealtimeEvent {
  const RealtimeEvent({
    required this.type,
    required this.data,
    required this.receivedAt,
  });

  final String type;
  final Map<String, dynamic> data;
  final DateTime receivedAt;
}

class RealtimeEventsService {
  RealtimeEventsService({
    required this._authSession,
    this.activityBus,
    this.onSyncInvalidated,
    this.enableRealtimeEvents = true,
    this.httpClientFactory,
  });

  static const Duration initialReconnectDelay = Duration(seconds: 3);
  static const Duration maxReconnectDelay = Duration(seconds: 30);

  static RealtimeEventsService? _global;
  static RealtimeEventsService? get global => _global;
  static void registerGlobal(RealtimeEventsService service) {
    _global = service;
  }

  static void clearGlobal(RealtimeEventsService service) {
    if (identical(_global, service)) {
      _global = null;
    }
  }

  final AuthSessionPort _authSession;
  final UserActivityBus? activityBus;
  final Future<void> Function()? onSyncInvalidated;
  final bool enableRealtimeEvents;
  final http.Client Function()? httpClientFactory;

  final StreamController<RealtimeEvent> _eventsController =
      StreamController<RealtimeEvent>.broadcast();

  RealtimeSseConnection? _connection;
  Timer? _reconnectTimer;
  Timer? _syncDebounceTimer;
  Duration _reconnectDelay = initialReconnectDelay;
  bool _started = false;
  bool _connected = false;
  bool _disposed = false;
  int _connectEpoch = 0;
  String? _connectedUserId;
  String? _connectedBaseUrl;

  Stream<RealtimeEvent> get events => _eventsController.stream;
  bool get isStarted => _started;
  bool get isConnected => _connected;

  void start() {
    if (_disposed || !enableRealtimeEvents || _started) {
      return;
    }
    _started = true;
    _authSession.addListener(_handleAuthChanged);
    _handleAuthChanged();
  }

  Future<void> stop() async {
    if (!_started) {
      await _disconnect();
      return;
    }
    _started = false;
    _authSession.removeListener(_handleAuthChanged);
    await _disconnect();
  }

  void _handleAuthChanged() {
    if (_disposed || !_started || !enableRealtimeEvents) return;
    if (!_authSession.isSignedIn) {
      _connectedUserId = null;
      _connectedBaseUrl = null;
      unawaited(_disconnect());
      return;
    }
    final nextUserId = _authSession.currentUserId?.trim();
    final nextBaseUrl = _normalizeBaseUrl(_authSession.apiBaseUrl);
    if (_connection != null &&
        nextUserId == _connectedUserId &&
        nextBaseUrl == _connectedBaseUrl) {
      return;
    }
    _connectedUserId = nextUserId;
    _connectedBaseUrl = nextBaseUrl;
    _reconnectDelay = initialReconnectDelay;
    unawaited(_reconnectNow());
  }

  Future<void> _reconnectNow() async {
    await _disconnect();
    if (_disposed || !_started || !enableRealtimeEvents || !_authSession.isSignedIn) {
      return;
    }
    await _connect();
  }

  Future<void> _connect() async {
    if (_disposed || !_started || !enableRealtimeEvents || !_authSession.isSignedIn) {
      return;
    }
    final epoch = ++_connectEpoch;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;

    String? token;
    try {
      token = await _authSession.getValidAccessToken();
    } catch (_) {
      token = null;
    }

    if (_disposed ||
        !_started ||
        epoch != _connectEpoch ||
        !_authSession.isSignedIn) {
      return;
    }

    final cleanToken = token?.trim() ?? '';
    if (cleanToken.isEmpty) {
      _scheduleReconnect(epoch);
      return;
    }

    final baseUrl = _normalizeBaseUrl(_authSession.apiBaseUrl);
    final uri = Uri.parse('$baseUrl/v1/events/stream').replace(
      queryParameters: {'access_token': cleanToken},
    );

    final conn = await openRealtimeSseConnection(
      uri: uri,
      accessToken: cleanToken,
      httpClientFactory: httpClientFactory,
      onConnected: () {
        if (_disposed || epoch != _connectEpoch) return;
        _connected = true;
        _reconnectDelay = initialReconnectDelay;
      },
      onEvent: (eventType, rawData) {
        if (_disposed || epoch != _connectEpoch) return;
        handleRawEvent(eventType, rawData);
      },
      onDisconnected: (_) {
        if (_disposed || epoch != _connectEpoch) return;
        _connected = false;
        _connection = null;
        if (_started && _authSession.isSignedIn) {
          _scheduleReconnect(epoch);
        }
      },
    );

    if (_disposed || !_started || epoch != _connectEpoch) {
      await conn.close();
      return;
    }
    _connection = conn;
  }

  void _scheduleReconnect(int epoch) {
    if (_disposed || !_started || !enableRealtimeEvents || epoch != _connectEpoch) {
      return;
    }
    _reconnectTimer?.cancel();
    final delay = _reconnectDelay;
    final nextSeconds = (delay.inSeconds * 2).clamp(
      initialReconnectDelay.inSeconds,
      maxReconnectDelay.inSeconds,
    );
    _reconnectDelay = Duration(seconds: nextSeconds);

    _reconnectTimer = Timer(delay, () {
      if (_disposed ||
          !_started ||
          epoch != _connectEpoch ||
          !_authSession.isSignedIn) {
        return;
      }
      unawaited(_connect());
    });
  }

  Future<void> _disconnect() async {
    _connectEpoch += 1;
    _connected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _syncDebounceTimer?.cancel();
    _syncDebounceTimer = null;
    final active = _connection;
    _connection = null;
    if (active != null) {
      try {
        await active.close();
      } catch (_) {}
    }
  }

  void handleRawEvent(String eventType, String rawData) {
    if (_disposed) return;
    final cleanType = eventType.trim().isEmpty ? 'message' : eventType.trim();
    Map<String, dynamic> payload = const <String, dynamic>{};
    if (rawData.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawData);
        if (decoded is Map<String, dynamic>) {
          payload = decoded;
        } else if (decoded is Map) {
          payload = Map<String, dynamic>.from(decoded);
        } else {
          payload = <String, dynamic>{'value': decoded};
        }
      } catch (_) {
        payload = <String, dynamic>{'raw': rawData};
      }
    }

    if (cleanType == 'connected') {
      _connected = true;
      _reconnectDelay = initialReconnectDelay;
    }

    final event = RealtimeEvent(
      type: cleanType,
      data: payload,
      receivedAt: DateTime.now().toUtc(),
    );
    if (!_eventsController.isClosed) {
      _eventsController.add(event);
    }

    if (cleanType == 'notification') {
      activityBus?.notifyNotificationsChanged();
    } else if (cleanType == 'sync_invalidated') {
      _scheduleSyncRefresh();
    }
  }

  @visibleForTesting
  void emitEventForTesting(RealtimeEvent event) {
    if (_disposed) return;
    if (!_eventsController.isClosed) {
      _eventsController.add(event);
    }
    if (event.type == 'notification') {
      activityBus?.notifyNotificationsChanged();
    } else if (event.type == 'sync_invalidated') {
      _scheduleSyncRefresh();
    }
  }

  void _scheduleSyncRefresh() {
    _syncDebounceTimer?.cancel();
    _syncDebounceTimer = Timer(const Duration(milliseconds: 450), () {
      if (_disposed || !_authSession.isSignedIn) return;
      final cb = onSyncInvalidated;
      if (cb != null) {
        unawaited(cb());
      } else {
        activityBus?.notifyAllSynced();
      }
    });
  }

  String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    clearGlobal(this);
    await stop();
    await _eventsController.close();
  }
}
