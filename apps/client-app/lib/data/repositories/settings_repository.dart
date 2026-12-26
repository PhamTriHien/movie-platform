import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/user_activity_bus.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/viewer_profile.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';

class SettingsRepository extends ChangeNotifier {
  SettingsRepository({
    required this._localDb,
    this._activeProfileIdProvider,
    this._apiClient,
    this._authSession,
    this.activityBus,
    this._onBackupImported,
  });

  static const settingsKey = 'app_settings_v1';
  static const settingsUpdatedAtKey = 'settings_updated_at_v1';

  final LocalOfflineDb _localDb;
  final String Function()? _activeProfileIdProvider;
  final ApiClient? _apiClient;
  final AuthSessionPort? _authSession;
  final UserActivityBus? activityBus;
  Future<void> Function()? _onBackupImported;
  AppSettings _current = const AppSettings();

  void attachOnBackupImported(Future<void> Function() callback) {
    _onBackupImported = callback;
  }

  bool get _canSyncRemote =>
      _apiClient != null && (_authSession?.isSignedIn ?? false);

  String get _activeProfileId =>
      _activeProfileIdProvider?.call() ?? ViewerProfile.defaultProfileId;

  AppSettings get current => _current;

  Future<void> load() async {
    final raw = await _localDb.getSetting(settingsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        _current = AppSettings.fromJson(decoded);
      } catch (_) {
        _current = const AppSettings();
      }
    } else {
      _current = const AppSettings();
    }
    notifyListeners();
  }

  Future<void> update(AppSettings next) async {
    _current = next;
    await _localDb.setSetting(settingsKey, jsonEncode(next.toJson()));
    await _localDb.setSetting(
      settingsUpdatedAtKey,
      DateTime.now().toUtc().toIso8601String(),
    );
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(_syncRemoteSettings(next, _activeProfileId));
    }
  }

  Future<void> clearWatchHistory() async {
    await _localDb.clearAllWatchProgress(profileId: _activeProfileId);
    activityBus?.notifyWatchProgressChanged();
    if (_canSyncRemote) {
      unawaited(_clearRemoteWatchHistory(_activeProfileId));
    }
  }

  Future<void> clearSearchHistory() async {
    await _localDb.clearSearchHistory(profileId: _activeProfileId);
    activityBus?.notifySearchHistoryChanged();
    if (_canSyncRemote) {
      unawaited(_clearRemoteSearchHistory(_activeProfileId));
    }
  }

  Future<String> exportUserBackupJson() async {
    final payload = await _localDb.exportBackupPayload();
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<int> importUserBackupJson(
    String rawJson, {
    bool syncToCloud = true,
  }) async {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Dữ liệu sao lưu trống.');
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      throw const FormatException('Định dạng tệp sao lưu không hợp lệ.');
    }
    final payload = decoded is Map<String, dynamic>
        ? decoded
        : Map<String, dynamic>.from(decoded);
    final importedCount = await _localDb.importBackupPayload(payload);
    await load();
    activityBus?.notifyAllSynced();
    if (syncToCloud && (_authSession?.isSignedIn ?? false)) {
      final onImported = _onBackupImported;
      if (onImported != null) {
        unawaited(onImported());
      } else if (_canSyncRemote) {
        unawaited(_syncRemoteSettings(_current, _activeProfileId));
      }
    }
    return importedCount;
  }

  Future<void> _syncRemoteSettings(AppSettings next, String profileId) async {
    try {
      await _apiClient!.putJson(
        '/v1/activity/settings',
        body: {
          'settings': next.toJson(),
          'activeProfileId': profileId,
        },
      );
    } catch (_) {}
  }

  Future<void> _clearRemoteWatchHistory(String profileId) async {
    try {
      await _apiClient!.deleteJson(
        '/v1/activity/progress',
        queryParameters: {'profileId': profileId},
      );
    } catch (_) {}
  }

  Future<void> _clearRemoteSearchHistory(String profileId) async {
    try {
      await _apiClient!.deleteJson(
        '/v1/activity/search-history',
        queryParameters: {'profileId': profileId},
      );
    } catch (_) {}
  }
}
