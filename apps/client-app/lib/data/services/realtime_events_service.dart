import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/user_activity_bus.dart';
import '../../domain/models/playback_models.dart';
import '../../domain/ports/auth_session_port.dart';
import 'realtime_events_service_io.dart'
    if (dart.library.js_interop) 'realtime_events_service_web.dart';

class RealtimeEvent {
  const RealtimeEvent({
    required this.type,
    required this.data,
    required this.receivedAt,
    this.eventId,
    this.handoffEvent,
    this.remoteCommand,
    this.devicePlaybackState,
    this.remoteCommandAck,
  });

  final String type;
  final Map<String, dynamic> data;
  final DateTime receivedAt;
  final String? eventId;
  final PlaybackHandoffEvent? handoffEvent;
  final RemoteControlCommand? remoteCommand;
  final ({String deviceId, DevicePlaybackState state})? devicePlaybackState;
  final RemoteCommandAck? remoteCommandAck;
}

class RealtimeEventsService {
  RealtimeEventsService({
    required this._authSession,
    this.activityBus,
    this.onSyncInvalidated,
    this.enableRealtimeEvents = true,
    this.httpClientFactory,
    this.deviceIdProvider,
    this.deviceNameProvider,
    this.platformProvider,
    this.isWebOverride,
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
  final Future<String> Function()? deviceIdProvider;
  final String Function()? deviceNameProvider;
  final String Function()? platformProvider;
  @visibleForTesting
  final bool? isWebOverride;

  bool get _isWeb => isWebOverride ?? kIsWeb;

  final StreamController<RealtimeEvent> _eventsController =
      StreamController<RealtimeEvent>.broadcast();

  RealtimeSseConnection? _connection;
  Future<void> Function()? _inFlightAbort;
  Timer? _reconnectTimer;
  Timer? _syncDebounceTimer;
  Duration _reconnectDelay = initialReconnectDelay;
  bool _started = false;
  bool _connected = false;
  bool _disposed = false;
  int _connectEpoch = 0;
  String? _connectedUserId;
  String? _connectedBaseUrl;
  String? _lastEventId;

  Stream<RealtimeEvent> get events => _eventsController.stream;
  Stream<PlaybackHandoffEvent> get handoffEvents => _eventsController.stream
      .where((event) => event.handoffEvent != null)
      .map((event) => event.handoffEvent!);
  Stream<RemoteControlCommand> get remoteCommands => _eventsController.stream
      .where((event) => event.remoteCommand != null)
      .map((event) => event.remoteCommand!);
  Stream<({String deviceId, DevicePlaybackState state})>
      get devicePlaybackStates => _eventsController.stream
          .where((event) => event.devicePlaybackState != null)
          .map((event) => event.devicePlaybackState!);
  Stream<RemoteCommandAck> get remoteCommandAcks => _eventsController.stream
      .where((event) => event.remoteCommandAck != null)
      .map((event) => event.remoteCommandAck!);
  String? get lastEventId => _lastEventId;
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
      _lastEventId = null;
      unawaited(_disconnect());
      return;
    }
    final nextUserId = _authSession.currentUserId?.trim();
    final nextBaseUrl = _normalizeBaseUrl(_authSession.apiBaseUrl);
    if (_connection != null &&
        !_connection!.isClosed &&
        nextUserId == _connectedUserId &&
        nextBaseUrl == _connectedBaseUrl) {
      return;
    }
    if (nextUserId != _connectedUserId || nextBaseUrl != _connectedBaseUrl) {
      _lastEventId = null;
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
    final deviceMeta = await _resolveDeviceMeta();
    final ticketResult = await _requestSseTicket(baseUrl, cleanToken);
    if (_disposed ||
        !_started ||
        epoch != _connectEpoch ||
        !_authSession.isSignedIn) {
      return;
    }
    if (ticketResult.unauthorized) {
      _scheduleReconnect(epoch);
      return;
    }

    final ticket = ticketResult.ticket;
    if (ticket == null && _isWeb) {
      // Never expose bearer JWTs in browser EventSource URLs; retry ticket minting.
      _scheduleReconnect(epoch);
      return;
    }
    final replayEventId = _lastEventId;
    final queryParams = <String, String>{
      'ticket': ?ticket,
      if (deviceMeta.deviceId != null) 'deviceId': deviceMeta.deviceId!,
      if (deviceMeta.deviceName != null) 'deviceName': deviceMeta.deviceName!,
      if (deviceMeta.platform != null) 'platform': deviceMeta.platform!,
      if (replayEventId != null && replayEventId.isNotEmpty)
        'lastEventId': replayEventId,
    };
    final uri = Uri.parse('$baseUrl/v1/events/stream').replace(
      queryParameters: queryParams.isEmpty ? null : queryParams,
    );

    final conn = await openRealtimeSseConnection(
      uri: uri,
      accessToken: ticket != null ? '' : cleanToken,
      lastEventId: replayEventId,
      httpClientFactory: httpClientFactory,
      onRegisterAbort: (abort) {
        if (_disposed || !_started || epoch != _connectEpoch) {
          unawaited(abort());
          return;
        }
        _inFlightAbort = abort;
      },
      onConnected: () {
        if (_disposed || epoch != _connectEpoch) return;
        _connected = true;
        _reconnectDelay = initialReconnectDelay;
      },
      onEvent: (eventType, rawData, {String? eventId}) {
        if (_disposed || epoch != _connectEpoch) return;
        handleRawEvent(eventType, rawData, eventId: eventId);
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

    if (epoch == _connectEpoch) {
      _inFlightAbort = null;
    }
    if (_disposed || !_started || epoch != _connectEpoch) {
      await conn.close();
      return;
    }
    if (conn.isClosed) {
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
    final abort = _inFlightAbort;
    _inFlightAbort = null;
    if (abort != null) {
      try {
        await abort();
      } catch (_) {}
    }
    final active = _connection;
    _connection = null;
    if (active != null) {
      try {
        await active.close();
      } catch (_) {}
    }
  }

  Future<({String? deviceId, String? deviceName, String? platform})>
      _resolveDeviceMeta() async {
    String? deviceId;
    try {
      final raw = await (deviceIdProvider?.call() ??
          _authSession.getOrCreateDeviceFingerprint());
      final clean = raw.trim();
      if (clean.isNotEmpty) deviceId = clean;
    } catch (_) {}

    String? deviceName;
    try {
      final raw = deviceNameProvider?.call() ?? _authSession.getDeviceName();
      final clean = raw.trim();
      if (clean.isNotEmpty) deviceName = clean;
    } catch (_) {}

    String? platform;
    try {
      final raw = platformProvider?.call() ?? _authSession.getPlatformName();
      final clean = raw.trim().toLowerCase();
      if (clean.isNotEmpty) platform = clean;
    } catch (_) {}

    return (deviceId: deviceId, deviceName: deviceName, platform: platform);
  }

  Future<({String? ticket, bool unauthorized})> _requestSseTicket(
    String baseUrl,
    String accessToken,
  ) async {
    final client = httpClientFactory?.call() ?? http.Client();
    try {
      final response = await client
          .post(
            Uri.parse('$baseUrl/v1/events/ticket'),
            headers: {
              'Accept': 'application/json',
              'Authorization': 'Bearer $accessToken',
            },
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 401) {
        return (ticket: null, unauthorized: true);
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) {
          final rawTicket = decoded['ticket']?.toString().trim();
          if (rawTicket != null && rawTicket.isNotEmpty) {
            return (ticket: rawTicket, unauthorized: false);
          }
        }
      }
      return (ticket: null, unauthorized: false);
    } catch (_) {
      return (ticket: null, unauthorized: false);
    } finally {
      client.close();
    }
  }

  void handleRawEvent(
    String eventType,
    String rawData, {
    String? eventId,
  }) {
    if (_disposed) return;
    final cleanEventId = eventId?.trim();
    if (cleanEventId != null && cleanEventId.isNotEmpty) {
      _lastEventId = cleanEventId;
    }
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

    PlaybackHandoffEvent? handoffEvent;
    RemoteControlCommand? remoteCommand;
    ({String deviceId, DevicePlaybackState state})? devicePlaybackState;
    RemoteCommandAck? remoteCommandAck;
    if (cleanType == 'playback_handoff' && payload.isNotEmpty) {
      final parsed = PlaybackHandoffEvent.fromJson(payload);
      if (parsed.titleSlug.isNotEmpty) {
        handoffEvent = parsed;
      }
    } else if (cleanType == 'remote_command' && payload.isNotEmpty) {
      final parsed = RemoteControlCommand.fromJson(payload);
      if (parsed.command.isNotEmpty) {
        remoteCommand = parsed;
      }
    } else if (cleanType == 'device_playback_state' && payload.isNotEmpty) {
      final deviceId = payload['deviceId']?.toString().trim() ?? '';
      if (deviceId.isNotEmpty) {
        final rawState = payload['playbackState'];
        final stateMap = rawState is Map
            ? Map<String, dynamic>.from(rawState)
            : payload;
        devicePlaybackState = (
          deviceId: deviceId,
          state: DevicePlaybackState.fromJson(stateMap),
        );
      }
    } else if (cleanType == 'remote_command_ack' && payload.isNotEmpty) {
      final parsed = RemoteCommandAck.fromJson(payload);
      if (parsed.deviceId.isNotEmpty && parsed.command.isNotEmpty) {
        remoteCommandAck = parsed;
      }
    }

    final event = RealtimeEvent(
      type: cleanType,
      data: payload,
      receivedAt: DateTime.now().toUtc(),
      eventId: (cleanEventId != null && cleanEventId.isNotEmpty)
          ? cleanEventId
          : null,
      handoffEvent: handoffEvent,
      remoteCommand: remoteCommand,
      devicePlaybackState: devicePlaybackState,
      remoteCommandAck: remoteCommandAck,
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
    final cleanEventId = event.eventId?.trim();
    if (cleanEventId != null && cleanEventId.isNotEmpty) {
      _lastEventId = cleanEventId;
    }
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
