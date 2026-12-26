import 'dart:async';
import 'dart:convert';

import '../../domain/models/commercial_models.dart';
import '../services/api_client.dart';
import 'watch_party_socket.dart';

class WatchPartyRepository {
  WatchPartyRepository({required this.apiClient});

  final ApiClient apiClient;
  WatchPartySocketConnection? _socket;
  StreamSubscription<dynamic>? _socketSub;
  StreamController<WatchPartyWsEvent>? _eventController;
  final StreamController<WatchPartyReaction> _reactionController =
      StreamController<WatchPartyReaction>.broadcast();
  Timer? _reconnectTimer;
  Timer? _clockPingTimer;
  bool _manuallyDisconnected = false;
  bool _kickedFromRoom = false;
  bool _disposed = false;
  int _reconnectAttempts = 0;
  int _connectionEpoch = 0;
  double? _smoothedClockOffsetMs;
  String? _activeCode;
  String? _activeName;
  bool _activeIsHost = false;
  String? _activeHostToken;

  static const int maxReconnectAttempts = 6;
  static const Duration clockPingInterval = Duration(seconds: 30);
  static const List<Duration> _reconnectDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  bool get isConnected => _socket?.isOpen ?? false;
  Stream<WatchPartyReaction> get reactions => _reactionController.stream;
  int get serverClockOffsetMs => _smoothedClockOffsetMs?.round() ?? 0;
  DateTime get calibratedServerNow => DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch + serverClockOffsetMs,
        isUtc: true,
      );

  Uri buildWebSocketUri({
    required String code,
    required String name,
    required bool isHost,
    String? hostToken,
  }) {
    final baseUri = Uri.parse(apiClient.currentBaseUrl);
    final wsScheme = baseUri.scheme == 'https' ? 'wss' : 'ws';
    final basePath = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    final cleanToken = hostToken?.trim();
    return baseUri.replace(
      scheme: wsScheme,
      path: '$basePath/v1/watch-party/ws',
      queryParameters: {
        'code': code.trim().toUpperCase(),
        'name': name.trim().isEmpty ? 'Khán giả' : name.trim(),
        'role': isHost ? 'host' : 'guest',
        if (isHost && cleanToken != null && cleanToken.isNotEmpty)
          'hostToken': cleanToken,
      },
    );
  }

  Future<WatchPartyRoom> createRoom({
    required String titleSlug,
    required String titleName,
    required String episodeId,
    int? episodeNumber,
    required String hostName,
  }) async {
    final json = await apiClient.postJson(
      '/v1/watch-party/rooms',
      body: {
        'titleSlug': titleSlug,
        'titleName': titleName,
        'episodeId': episodeId,
        'episodeNumber': ?episodeNumber,
        'hostName': hostName.trim().isEmpty ? 'Chủ phòng' : hostName.trim(),
      },
    );
    return WatchPartyRoom.fromJson(json as Map<String, dynamic>);
  }

  Future<WatchPartyRoom> fetchRoom(String code) async {
    final cleanCode = code.trim().toUpperCase();
    final json = await apiClient.getJson(
      '/v1/watch-party/rooms/${Uri.encodeComponent(cleanCode)}',
      authenticated: false,
    );
    return WatchPartyRoom.fromJson(json as Map<String, dynamic>);
  }

  Future<Stream<WatchPartyWsEvent>> connectToRoom({
    required String code,
    required String name,
    required bool isHost,
    String? hostToken,
  }) async {
    if (_disposed) {
      throw StateError('WatchPartyRepository has been disposed');
    }
    await disconnect();
    _manuallyDisconnected = false;
    _kickedFromRoom = false;
    _reconnectAttempts = 0;
    _smoothedClockOffsetMs = null;
    _activeCode = code;
    _activeName = name;
    _activeIsHost = isHost;
    _activeHostToken = hostToken;

    final controller = StreamController<WatchPartyWsEvent>.broadcast();
    _eventController = controller;
    final epoch = ++_connectionEpoch;

    final uri = buildWebSocketUri(
      code: code,
      name: name,
      isHost: isHost,
      hostToken: hostToken,
    );
    final ws = await WatchPartySocketConnection.connect(uri);
    if (_disposed || epoch != _connectionEpoch || controller.isClosed) {
      await ws.close();
      return controller.stream;
    }
    _socket = ws;
    _attachSocket(ws, controller, epoch);
    return controller.stream;
  }

  Future<void> reconnectNow() async {
    if (_disposed) return;
    final controller = _eventController;
    final uri = _currentReconnectUri();
    if (controller == null || controller.isClosed || uri == null) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stopClockSync();
    _manuallyDisconnected = false;
    _kickedFromRoom = false;
    _reconnectAttempts = 0;
    final epoch = ++_connectionEpoch;

    await _socketSub?.cancel();
    _socketSub = null;
    final oldSocket = _socket;
    _socket = null;
    if (oldSocket != null) {
      await oldSocket.close();
    }

    try {
      final nextWs = await WatchPartySocketConnection.connect(uri);
      if (_disposed ||
          _manuallyDisconnected ||
          _kickedFromRoom ||
          controller.isClosed ||
          _eventController != controller ||
          epoch != _connectionEpoch) {
        await nextWs.close();
        return;
      }
      _socket = nextWs;
      _reconnectAttempts = 0;
      _attachSocket(nextWs, controller, epoch);
    } catch (err) {
      if (_disposed ||
          _manuallyDisconnected ||
          _kickedFromRoom ||
          controller.isClosed ||
          _eventController != controller ||
          epoch != _connectionEpoch) {
        return;
      }
      controller.add(
        WatchPartyWsEvent(type: 'error', errorMessage: err.toString()),
      );
      _scheduleReconnect(controller, epoch);
    }
  }

  void sendClockPing() {
    final ws = _socket;
    if (ws == null || !ws.isOpen) return;
    ws.send(
      jsonEncode({
        'type': 'clock_ping',
        'clientSentAtMs': DateTime.now().millisecondsSinceEpoch,
      }),
    );
  }

  void _startClockSync() {
    _clockPingTimer?.cancel();
    sendClockPing();
    _clockPingTimer = Timer.periodic(clockPingInterval, (_) {
      sendClockPing();
    });
  }

  void _stopClockSync() {
    _clockPingTimer?.cancel();
    _clockPingTimer = null;
  }

  void _handleClockPong(Map<String, dynamic> decoded) {
    final clientSentAtMs = (decoded['clientSentAtMs'] as num?)?.toInt();
    final serverTimeMs = (decoded['serverTimeMs'] as num?)?.toInt();
    if (clientSentAtMs == null || serverTimeMs == null || serverTimeMs <= 0) {
      return;
    }
    final receivedAtMs = DateTime.now().millisecondsSinceEpoch;
    final offsetMs = serverTimeMs - ((clientSentAtMs + receivedAtMs) ~/ 2);
    final prev = _smoothedClockOffsetMs;
    _smoothedClockOffsetMs =
        prev == null ? offsetMs.toDouble() : (prev * 0.7) + (offsetMs * 0.3);
  }

  Uri? _currentReconnectUri() {
    final code = _activeCode;
    final name = _activeName;
    if (code == null || name == null) return null;
    return buildWebSocketUri(
      code: code,
      name: name,
      isHost: _activeIsHost,
      hostToken: _activeIsHost ? _activeHostToken : null,
    );
  }

  void _attachSocket(
    WatchPartySocketConnection ws,
    StreamController<WatchPartyWsEvent> controller,
    int epoch,
  ) {
    _socketSub?.cancel();
    _startClockSync();
    _socketSub = ws.listen(
      (raw) {
        if (_disposed || controller.isClosed || epoch != _connectionEpoch) {
          return;
        }
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            if (decoded['type'] == 'clock_pong') {
              _handleClockPong(decoded);
              return;
            }
            final event = WatchPartyWsEvent.fromJson(decoded);
            if (event.type == 'room_snapshot' || event.type == 'room_state') {
              _reconnectAttempts = 0;
              if (event.selfIsHost != null) {
                _activeIsHost = event.selfIsHost!;
              }
            } else if (event.type == 'host_promoted') {
              _activeIsHost = event.isHost ?? true;
              final nextToken = event.hostToken?.trim();
              if (nextToken != null && nextToken.isNotEmpty) {
                _activeHostToken = nextToken;
              }
            } else if (event.type == 'kicked') {
              _kickedFromRoom = true;
            } else if (event.type == 'reaction' && event.reaction != null) {
              if (!_reactionController.isClosed) {
                _reactionController.add(event.reaction!);
              }
            }
            controller.add(event);
          }
        } catch (_) {}
      },
      onError: (Object err) {
        if (!controller.isClosed && epoch == _connectionEpoch) {
          controller.add(
            WatchPartyWsEvent(type: 'error', errorMessage: err.toString()),
          );
        }
      },
      onDone: () {
        if (epoch != _connectionEpoch) return;
        if (identical(_socket, ws)) {
          _socket = null;
        }
        _stopClockSync();
        if (_disposed ||
            _manuallyDisconnected ||
            _kickedFromRoom ||
            controller.isClosed ||
            _eventController != controller) {
          if (!controller.isClosed) {
            controller.add(const WatchPartyWsEvent(type: 'disconnected'));
          }
          return;
        }
        _scheduleReconnect(controller, epoch);
      },
    );
  }

  void _scheduleReconnect(
    StreamController<WatchPartyWsEvent> controller,
    int epoch,
  ) {
    if (_disposed ||
        _manuallyDisconnected ||
        _kickedFromRoom ||
        controller.isClosed ||
        _eventController != controller ||
        epoch != _connectionEpoch) {
      return;
    }
    if (_reconnectAttempts >= maxReconnectAttempts) {
      controller.add(const WatchPartyWsEvent(type: 'disconnected'));
      return;
    }

    final delayIndex = _reconnectAttempts < _reconnectDelays.length
        ? _reconnectAttempts
        : _reconnectDelays.length - 1;
    final delay = _reconnectDelays[delayIndex];
    _reconnectAttempts += 1;
    controller.add(
      WatchPartyWsEvent(
        type: 'reconnecting',
        reconnectAttempt: _reconnectAttempts,
        reconnectDelaySeconds: delay.inSeconds,
      ),
    );
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () async {
      if (_disposed ||
          _manuallyDisconnected ||
          _kickedFromRoom ||
          controller.isClosed ||
          _eventController != controller ||
          epoch != _connectionEpoch) {
        return;
      }
      final uri = _currentReconnectUri();
      if (uri == null) {
        controller.add(const WatchPartyWsEvent(type: 'disconnected'));
        return;
      }
      try {
        final nextWs = await WatchPartySocketConnection.connect(uri);
        if (_disposed ||
            _manuallyDisconnected ||
            _kickedFromRoom ||
            controller.isClosed ||
            _eventController != controller ||
            epoch != _connectionEpoch) {
          await nextWs.close();
          return;
        }
        _socket = nextWs;
        _reconnectAttempts = 0;
        _attachSocket(nextWs, controller, epoch);
      } catch (err) {
        if (_disposed ||
            _manuallyDisconnected ||
            _kickedFromRoom ||
            controller.isClosed ||
            _eventController != controller ||
            epoch != _connectionEpoch) {
          return;
        }
        if (_reconnectAttempts >= maxReconnectAttempts) {
          controller.add(
            WatchPartyWsEvent(type: 'error', errorMessage: err.toString()),
          );
          controller.add(const WatchPartyWsEvent(type: 'disconnected'));
        } else {
          _scheduleReconnect(controller, epoch);
        }
      }
    });
  }

  void sendStateSync({
    required bool playing,
    required double positionSeconds,
    double playbackRate = 1.0,
    String? episodeId,
  }) {
    final ws = _socket;
    if (ws == null || !ws.isOpen) return;
    ws.send(
      jsonEncode({
        'type': 'state_sync',
        'playing': playing,
        'isPlaying': playing,
        'positionSeconds': positionSeconds,
        'playbackRate': playbackRate,
        if (episodeId != null && episodeId.isNotEmpty) 'episodeId': episodeId,
      }),
    );
  }

  void sendChat(String text) {
    final ws = _socket;
    final clean = text.trim();
    if (ws == null || !ws.isOpen || clean.isEmpty) return;
    ws.send(
      jsonEncode({
        'type': 'chat_message',
        'text': clean,
      }),
    );
  }

  void sendReaction(String emoji) {
    final ws = _socket;
    final clean = emoji.trim();
    if (ws == null ||
        !ws.isOpen ||
        clean.isEmpty ||
        !WatchPartyReaction.allowedEmojis.contains(clean)) {
      return;
    }
    ws.send(
      jsonEncode({
        'type': 'reaction',
        'emoji': clean,
      }),
    );
  }

  void kickParticipant(String targetClientId) {
    final ws = _socket;
    final clean = targetClientId.trim();
    if (ws == null || !ws.isOpen || clean.isEmpty) return;
    ws.send(
      jsonEncode({
        'type': 'kick_participant',
        'targetClientId': clean,
      }),
    );
  }

  void transferHost(String targetClientId) {
    final ws = _socket;
    final clean = targetClientId.trim();
    if (ws == null || !ws.isOpen || clean.isEmpty) return;
    ws.send(
      jsonEncode({
        'type': 'transfer_host',
        'targetClientId': clean,
      }),
    );
  }

  Future<void> disconnect() async {
    _connectionEpoch += 1;
    _manuallyDisconnected = true;
    _kickedFromRoom = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stopClockSync();
    _reconnectAttempts = 0;
    _smoothedClockOffsetMs = null;
    _activeCode = null;
    _activeName = null;
    _activeIsHost = false;
    _activeHostToken = null;
    await _socketSub?.cancel();
    _socketSub = null;
    final ws = _socket;
    _socket = null;
    if (ws != null) {
      await ws.close();
    }
    final ctrl = _eventController;
    _eventController = null;
    if (ctrl != null && !ctrl.isClosed) {
      await ctrl.close();
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await disconnect();
    if (!_reactionController.isClosed) {
      await _reactionController.close();
    }
  }
}
