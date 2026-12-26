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
  bool _manuallyDisconnected = false;
  bool _kickedFromRoom = false;
  int _reconnectAttempts = 0;
  String? _activeCode;
  String? _activeName;
  bool _activeIsHost = false;
  String? _activeHostToken;

  static const List<Duration> _reconnectDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 6),
  ];

  bool get isConnected => _socket?.isOpen ?? false;
  Stream<WatchPartyReaction> get reactions => _reactionController.stream;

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
    await disconnect();
    _manuallyDisconnected = false;
    _kickedFromRoom = false;
    _reconnectAttempts = 0;
    _activeCode = code;
    _activeName = name;
    _activeIsHost = isHost;
    _activeHostToken = hostToken;

    final controller = StreamController<WatchPartyWsEvent>.broadcast();
    _eventController = controller;

    final uri = buildWebSocketUri(
      code: code,
      name: name,
      isHost: isHost,
      hostToken: hostToken,
    );
    final ws = await WatchPartySocketConnection.connect(uri);
    _socket = ws;
    _attachSocket(ws, controller);
    return controller.stream;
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
  ) {
    _socketSub?.cancel();
    _socketSub = ws.listen(
      (raw) {
        if (controller.isClosed) return;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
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
        if (!controller.isClosed) {
          controller.add(
            WatchPartyWsEvent(type: 'error', errorMessage: err.toString()),
          );
        }
      },
      onDone: () {
        if (_manuallyDisconnected ||
            _kickedFromRoom ||
            controller.isClosed ||
            _eventController != controller) {
          if (!controller.isClosed) {
            controller.add(const WatchPartyWsEvent(type: 'disconnected'));
          }
          return;
        }
        _scheduleReconnect(controller);
      },
    );
  }

  void _scheduleReconnect(
    StreamController<WatchPartyWsEvent> controller,
  ) {
    if (_manuallyDisconnected ||
        _kickedFromRoom ||
        controller.isClosed ||
        _eventController != controller) {
      return;
    }
    if (_reconnectAttempts >= _reconnectDelays.length) {
      controller.add(const WatchPartyWsEvent(type: 'disconnected'));
      return;
    }

    final delay = _reconnectDelays[_reconnectAttempts];
    _reconnectAttempts += 1;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () async {
      if (_manuallyDisconnected ||
          _kickedFromRoom ||
          controller.isClosed ||
          _eventController != controller) {
        return;
      }
      final uri = _currentReconnectUri();
      if (uri == null) {
        controller.add(const WatchPartyWsEvent(type: 'disconnected'));
        return;
      }
      try {
        final nextWs = await WatchPartySocketConnection.connect(uri);
        if (_manuallyDisconnected ||
            _kickedFromRoom ||
            controller.isClosed ||
            _eventController != controller) {
          await nextWs.close();
          return;
        }
        _socket = nextWs;
        _reconnectAttempts = 0;
        _attachSocket(nextWs, controller);
      } catch (err) {
        if (_manuallyDisconnected ||
            _kickedFromRoom ||
            controller.isClosed ||
            _eventController != controller) {
          return;
        }
        if (_reconnectAttempts >= _reconnectDelays.length) {
          controller.add(
            WatchPartyWsEvent(type: 'error', errorMessage: err.toString()),
          );
          controller.add(const WatchPartyWsEvent(type: 'disconnected'));
        } else {
          _scheduleReconnect(controller);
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
    _manuallyDisconnected = true;
    _kickedFromRoom = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;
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
}
