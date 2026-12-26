import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/repositories/playback_repository.dart';
import '../../../data/services/realtime_events_service.dart';
import '../../../domain/models/playback_models.dart';
import '../../../domain/ports/auth_session_port.dart';
import '../../core/user_error_formatter.dart';

class WatchHandoffRemoteController extends ChangeNotifier {
  WatchHandoffRemoteController({
    required this._playbackRepository,
    required this._authSession,
    this._realtimeEventsService,
  }) {
    _attachRealtimeListeners();
  }

  static const Duration broadcastThrottleInterval = Duration(seconds: 5);
  static const Duration forcedBroadcastDebounceInterval =
      Duration(milliseconds: 300);

  final PlaybackRepository _playbackRepository;
  final AuthSessionPort _authSession;
  final RealtimeEventsService? _realtimeEventsService;

  StreamSubscription<({String deviceId, DevicePlaybackState state})>?
      _deviceStatesSub;
  StreamSubscription<RemoteCommandAck>? _commandAcksSub;

  List<OnlineDevice> _devices = const <OnlineDevice>[];
  List<OnlineDevice> get devices => _devices;

  bool _isLoadingDevices = false;
  bool get isLoadingDevices => _isLoadingDevices;

  String? _devicesError;
  String? get devicesError => _devicesError;

  OnlineDevice? _activeRemoteTarget;
  OnlineDevice? get activeRemoteTarget => _activeRemoteTarget;

  final Map<String, DevicePlaybackState> _liveDeviceStates =
      <String, DevicePlaybackState>{};

  RemoteCommandAck? _lastCommandAck;
  RemoteCommandAck? get lastCommandAck => _lastCommandAck;

  String? _feedbackMessage;
  String? get feedbackMessage => _feedbackMessage;

  bool _feedbackIsError = false;
  bool get feedbackIsError => _feedbackIsError;

  bool _isSendingCommand = false;
  bool get isSendingCommand => _isSendingCommand;

  String? _cachedSelfDeviceId;
  DateTime? _lastBroadcastAt;
  String? _lastBroadcastSignature;
  bool _broadcastInFlight = false;
  Timer? _forcedBroadcastDebounceTimer;
  DevicePlaybackState? _pendingBroadcastState;
  String? _pendingBroadcastSignature;
  bool _pendingBroadcastDirty = false;
  final Map<String, int> _commandSeqByGroup = <String, int>{};
  final Map<String, String> _latestCommandIdByGroup = <String, String>{};
  final Set<String> _supersededCommandIds = <String>{};
  bool _disposed = false;

  String _commandGroupKey(String deviceId, String command) {
    final group = switch (command.trim().toLowerCase()) {
      'play' || 'pause' || 'toggle_play' || 'stop' => 'playback',
      'seek' || 'seek_delta' => 'seek',
      'volume' => 'volume',
      'next_episode' || 'prev_episode' => 'episode',
      final other => other,
    };
    return '$deviceId|$group';
  }

  void _markSupersededCommandId(String commandId) {
    if (_supersededCommandIds.length >= 200) {
      _supersededCommandIds.clear();
    }
    _supersededCommandIds.add(commandId);
  }

  void _clearCommandTracking() {
    _commandSeqByGroup.clear();
    _latestCommandIdByGroup.clear();
    _supersededCommandIds.clear();
  }

  DevicePlaybackState? playbackStateForDevice(String deviceId) {
    final clean = deviceId.trim();
    if (clean.isEmpty) return null;
    final live = _liveDeviceStates[clean];
    if (live != null) return live;
    for (final d in _devices) {
      if (d.deviceId == clean) return d.playbackState;
    }
    if (_activeRemoteTarget?.deviceId == clean) {
      return _activeRemoteTarget!.playbackState;
    }
    return null;
  }

  DevicePlaybackState? get activeTargetPlaybackState {
    final target = _activeRemoteTarget;
    if (target == null) return null;
    return playbackStateForDevice(target.deviceId);
  }

  void _attachRealtimeListeners() {
    final service = _realtimeEventsService;
    if (service == null) return;
    _deviceStatesSub = service.devicePlaybackStates.listen(
      _onDevicePlaybackStateEvent,
    );
    _commandAcksSub = service.remoteCommandAcks.listen(_onRemoteCommandAck);
  }

  void _onDevicePlaybackStateEvent(
    ({String deviceId, DevicePlaybackState state}) event,
  ) {
    if (_disposed) return;
    final deviceId = event.deviceId.trim();
    if (deviceId.isEmpty) return;
    _liveDeviceStates[deviceId] = event.state;

    var updatedList = false;
    if (_devices.isNotEmpty) {
      final next = _devices.map((device) {
        if (device.deviceId == deviceId) {
          updatedList = true;
          return device.copyWith(isOnline: true, playbackState: event.state);
        }
        return device;
      }).toList(growable: false);
      if (updatedList) {
        _devices = List<OnlineDevice>.unmodifiable(next);
      }
    }
    if (_activeRemoteTarget?.deviceId == deviceId) {
      _activeRemoteTarget = _activeRemoteTarget!.copyWith(
        isOnline: true,
        playbackState: event.state,
      );
    }
    notifyListeners();
  }

  void _onRemoteCommandAck(RemoteCommandAck ack) {
    if (_disposed) return;
    final deviceId = ack.deviceId.trim();
    if (deviceId.isEmpty) return;
    final ackCommandId = ack.commandId?.trim();
    if (ackCommandId != null && ackCommandId.isNotEmpty) {
      if (_supersededCommandIds.contains(ackCommandId)) {
        return;
      }
      final groupKey = _commandGroupKey(deviceId, ack.command);
      final latestExpectedId = _latestCommandIdByGroup[groupKey];
      if (latestExpectedId != null && latestExpectedId != ackCommandId) {
        return;
      }
    }
    final existing = playbackStateForDevice(deviceId);
    if (existing != null ||
        ack.positionSeconds != null ||
        ack.isPlaying != null ||
        ack.volume != null) {
      final base = existing ?? const DevicePlaybackState();
      final patched = base.copyWith(
        positionSeconds: ack.positionSeconds ?? base.positionSeconds,
        isPlaying: ack.isPlaying ?? base.isPlaying,
        volume: ack.volume ?? base.volume,
        updatedAt: ack.ackedAt ?? DateTime.now().toUtc(),
      );
      _liveDeviceStates[deviceId] = patched;
      if (_activeRemoteTarget?.deviceId == deviceId) {
        _activeRemoteTarget = _activeRemoteTarget!.copyWith(
          playbackState: patched,
        );
      }
    }
    if (_activeRemoteTarget?.deviceId == deviceId) {
      _lastCommandAck = ack;
      if (!ack.ok) {
        _feedbackMessage = (ack.error != null && ack.error!.trim().isNotEmpty)
            ? ack.error!.trim()
            : 'Thiết bị chưa thể thực hiện lệnh này.';
        _feedbackIsError = true;
      } else if (_feedbackIsError) {
        _feedbackMessage = null;
        _feedbackIsError = false;
      }
    }
    notifyListeners();
  }

  Future<String?> _resolveSelfDeviceId() async {
    final cached = _cachedSelfDeviceId;
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final fp = (await _authSession.getOrCreateDeviceFingerprint()).trim();
      if (fp.isNotEmpty) {
        _cachedSelfDeviceId = fp;
        return fp;
      }
    } catch (_) {}
    return null;
  }

  Future<List<OnlineDevice>> loadDevices() async {
    if (_disposed) return const <OnlineDevice>[];
    _isLoadingDevices = true;
    _devicesError = null;
    notifyListeners();
    try {
      final selfId = await _resolveSelfDeviceId();
      final all = await _playbackRepository.listOnlineDevices();
      if (_disposed) return const <OnlineDevice>[];
      final filtered = <OnlineDevice>[];
      for (final raw in all) {
        if (raw.deviceId.isEmpty || raw.deviceId == selfId) continue;
        final cachedLive = _liveDeviceStates[raw.deviceId];
        DevicePlaybackState? mergedState = raw.playbackState;
        if (cachedLive != null) {
          final rawUpdated = raw.playbackState?.updatedAt;
          final liveUpdated = cachedLive.updatedAt;
          if (mergedState == null ||
              (liveUpdated != null &&
                  (rawUpdated == null || liveUpdated.isAfter(rawUpdated)))) {
            mergedState = cachedLive;
          }
        }
        if (mergedState != null) {
          _liveDeviceStates[raw.deviceId] = mergedState;
        }
        filtered.add(raw.copyWith(playbackState: mergedState));
      }
      filtered.sort((a, b) {
        if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
        return a.deviceName.toLowerCase().compareTo(b.deviceName.toLowerCase());
      });
      _devices = List<OnlineDevice>.unmodifiable(filtered);
      if (_activeRemoteTarget != null) {
        final refreshed = _devices.cast<OnlineDevice?>().firstWhere(
              (d) => d?.deviceId == _activeRemoteTarget!.deviceId,
              orElse: () => null,
            );
        if (refreshed != null) {
          _activeRemoteTarget = refreshed;
        } else {
          _activeRemoteTarget =
              _activeRemoteTarget!.copyWith(isOnline: false);
        }
      }
      return _devices;
    } catch (e) {
      if (!_disposed) {
        _devicesError = formatUserError(e);
      }
      rethrow;
    } finally {
      if (!_disposed) {
        _isLoadingDevices = false;
        notifyListeners();
      }
    }
  }

  void selectRemoteTarget(
    OnlineDevice device, {
    DevicePlaybackState? seedState,
    String? feedbackMessage,
    bool feedbackIsError = false,
  }) {
    if (_disposed) return;
    if (_activeRemoteTarget?.deviceId != device.deviceId) {
      _clearCommandTracking();
    }
    final effectiveState = seedState ??
        playbackStateForDevice(device.deviceId) ??
        device.playbackState;
    if (effectiveState != null) {
      _liveDeviceStates[device.deviceId] = effectiveState;
    }
    _activeRemoteTarget = device.copyWith(playbackState: effectiveState);
    _feedbackMessage = feedbackMessage;
    _feedbackIsError = feedbackIsError;
    notifyListeners();
  }

  void clearRemoteTarget() {
    if (_disposed) return;
    _clearCommandTracking();
    _activeRemoteTarget = null;
    _feedbackMessage = null;
    _feedbackIsError = false;
    notifyListeners();
  }

  void setFeedback(String? message, {bool isError = false}) {
    if (_disposed) return;
    _feedbackMessage = message;
    _feedbackIsError = isError;
    notifyListeners();
  }

  Future<bool> sendRemoteCommand({
    required String command,
    num? value,
    String? deviceId,
  }) async {
    final targetId = (deviceId ?? _activeRemoteTarget?.deviceId)?.trim() ?? '';
    if (_disposed || targetId.isEmpty) return false;
    final cleanCmd = command.trim().toLowerCase();
    if (cleanCmd.isEmpty) return false;
    final groupKey = _commandGroupKey(targetId, cleanCmd);
    final reqSeq = (_commandSeqByGroup[groupKey] ?? 0) + 1;
    _commandSeqByGroup[groupKey] = reqSeq;
    final previousLatestId = _latestCommandIdByGroup.remove(groupKey);
    if (previousLatestId != null) {
      _markSupersededCommandId(previousLatestId);
    }
    final previousState = playbackStateForDevice(targetId);
    _applyOptimisticState(targetId, cleanCmd, value);
    _isSendingCommand = true;
    notifyListeners();
    try {
      final res = await _playbackRepository.sendRemoteCommand(
        deviceId: targetId,
        command: cleanCmd,
        value: value,
      );
      if (_disposed) return false;
      final returnedCommandId = res.commandId?.trim();
      if (returnedCommandId != null && returnedCommandId.isNotEmpty) {
        if (_commandSeqByGroup[groupKey] == reqSeq) {
          _latestCommandIdByGroup[groupKey] = returnedCommandId;
        } else {
          _markSupersededCommandId(returnedCommandId);
        }
      }
      final delivered = res.delivered > 0;
      if (delivered) {
        if (_feedbackIsError) {
          _feedbackMessage = null;
          _feedbackIsError = false;
        }
      } else {
        if (_commandSeqByGroup[groupKey] == reqSeq && previousState != null) {
          _restoreDevicePlaybackState(targetId, previousState);
        }
        _feedbackMessage = 'Thiết bị đích hiện đang ngoại tuyến.';
        _feedbackIsError = true;
      }
      return delivered;
    } catch (e) {
      if (!_disposed) {
        if (_commandSeqByGroup[groupKey] == reqSeq && previousState != null) {
          _restoreDevicePlaybackState(targetId, previousState);
        }
        _feedbackMessage = formatUserError(e);
        _feedbackIsError = true;
      }
      return false;
    } finally {
      if (!_disposed) {
        _isSendingCommand = false;
        notifyListeners();
      }
    }
  }

  void _restoreDevicePlaybackState(
    String deviceId,
    DevicePlaybackState state,
  ) {
    _liveDeviceStates[deviceId] = state;
    if (_activeRemoteTarget?.deviceId == deviceId) {
      _activeRemoteTarget =
          _activeRemoteTarget!.copyWith(playbackState: state);
    }
  }

  void _applyOptimisticState(String deviceId, String command, num? value) {
    final current = playbackStateForDevice(deviceId);
    if (current == null) return;
    DevicePlaybackState? next;
    switch (command) {
      case 'play':
        next = current.copyWith(isPlaying: true);
      case 'pause':
      case 'stop':
        next = current.copyWith(isPlaying: false);
      case 'toggle_play':
        next = current.copyWith(isPlaying: !current.isPlaying);
      case 'seek':
        if (value != null && value.isFinite) {
          final target = value.toDouble();
          final dur = current.durationSeconds;
          final clamped = (dur != null && dur > 0)
              ? target.clamp(0.0, dur).toDouble()
              : (target < 0 ? 0.0 : target);
          next = current.copyWith(positionSeconds: clamped);
        }
      case 'seek_delta':
        if (value != null && value.isFinite) {
          final target = current.positionSeconds + value.toDouble();
          final dur = current.durationSeconds;
          final clamped = (dur != null && dur > 0)
              ? target.clamp(0.0, dur).toDouble()
              : (target < 0 ? 0.0 : target);
          next = current.copyWith(positionSeconds: clamped);
        }
      case 'volume':
        if (value != null && value.isFinite) {
          next = current.copyWith(
            volume: value.toDouble().clamp(0.0, 100.0).toDouble(),
          );
        }
    }
    if (next != null) {
      _liveDeviceStates[deviceId] = next;
      if (_activeRemoteTarget?.deviceId == deviceId) {
        _activeRemoteTarget =
            _activeRemoteTarget!.copyWith(playbackState: next);
      }
    }
  }

  void broadcastSelfPlaybackState({
    required DevicePlaybackState state,
    bool force = false,
  }) {
    if (_disposed || !_authSession.isSignedIn) return;
    final now = DateTime.now();
    final posBucket =
        force ? state.positionSeconds.round() : (state.positionSeconds ~/ 5);
    final volBucket = state.volume?.round() ?? -1;
    final signature =
        '${state.titleSlug ?? ''}|${state.episodeId ?? ''}|${state.isPlaying}|$volBucket|$posBucket';

    if (!force) {
      if (_broadcastInFlight || _forcedBroadcastDebounceTimer != null) return;
      if (_lastBroadcastAt != null &&
          now.difference(_lastBroadcastAt!) < broadcastThrottleInterval) {
        return;
      }
      if (_lastBroadcastSignature == signature) return;
      _dispatchNow(state, signature, now);
      return;
    }

    if (_lastBroadcastSignature == signature &&
        !_pendingBroadcastDirty &&
        _forcedBroadcastDebounceTimer == null &&
        _lastBroadcastAt != null &&
        now.difference(_lastBroadcastAt!) < forcedBroadcastDebounceInterval) {
      return;
    }

    _pendingBroadcastState = state;
    _pendingBroadcastSignature = signature;
    _pendingBroadcastDirty = true;

    if (_broadcastInFlight) {
      _forcedBroadcastDebounceTimer?.cancel();
      _forcedBroadcastDebounceTimer = null;
      return;
    }

    _scheduleForcedBroadcastTimer();
  }

  void _scheduleForcedBroadcastTimer() {
    _forcedBroadcastDebounceTimer?.cancel();
    _forcedBroadcastDebounceTimer = Timer(forcedBroadcastDebounceInterval, () {
      _forcedBroadcastDebounceTimer = null;
      if (_disposed || _broadcastInFlight || !_pendingBroadcastDirty) return;
      final nextState = _pendingBroadcastState;
      final nextSignature = _pendingBroadcastSignature;
      _pendingBroadcastDirty = false;
      _pendingBroadcastState = null;
      _pendingBroadcastSignature = null;
      if (nextState == null || nextSignature == null) return;
      _dispatchNow(nextState, nextSignature, DateTime.now());
    });
  }

  void _dispatchNow(
    DevicePlaybackState state,
    String signature,
    DateTime timestamp,
  ) {
    _lastBroadcastAt = timestamp;
    _lastBroadcastSignature = signature;
    _broadcastInFlight = true;
    unawaited(_dispatchSelfPlaybackState(state));
  }

  Future<void> _dispatchSelfPlaybackState(DevicePlaybackState state) async {
    try {
      final selfId = await _resolveSelfDeviceId();
      if (_disposed || selfId == null || selfId.isEmpty) return;
      await _playbackRepository.sendDevicePlaybackState(
        deviceId: selfId,
        state: state,
      );
    } catch (_) {
    } finally {
      _broadcastInFlight = false;
      if (!_disposed && _pendingBroadcastDirty && _pendingBroadcastState != null) {
        _scheduleForcedBroadcastTimer();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _forcedBroadcastDebounceTimer?.cancel();
    _forcedBroadcastDebounceTimer = null;
    _pendingBroadcastDirty = false;
    _pendingBroadcastState = null;
    _pendingBroadcastSignature = null;
    _clearCommandTracking();
    _deviceStatesSub?.cancel();
    _deviceStatesSub = null;
    _commandAcksSub?.cancel();
    _commandAcksSub = null;
    super.dispose();
  }
}
