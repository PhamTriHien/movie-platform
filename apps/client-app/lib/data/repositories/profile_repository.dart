import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/viewer_profile.dart';
import '../../domain/ports/auth_session_port.dart';
import '../services/api_client.dart';
import '../services/local_offline_db.dart';
import '../services/secure_key_value_store.dart';
import 'settings_repository.dart';

class ProfileRepository extends ChangeNotifier {
  ProfileRepository({
    required this._localDb,
    required this._secureStore,
    this._apiClient,
    this._authSession,
  });

  static const keyActiveProfileId = 'active_viewer_profile_id_v1';
  static const keyKidsPinHash = 'kids_pin_hash_v1';

  final LocalOfflineDb _localDb;
  final SecureKeyValueStore _secureStore;
  final ApiClient? _apiClient;
  final AuthSessionPort? _authSession;
  final Uuid _uuid = const Uuid();

  bool get _canSyncRemote =>
      _apiClient != null && (_authSession?.isSignedIn ?? false);

  List<ViewerProfile> _profiles = const [];
  String _activeProfileId = ViewerProfile.defaultProfileId;
  bool _hasKidsPin = false;
  bool _loaded = false;

  List<ViewerProfile> get profiles => _profiles;
  String get activeProfileId => _activeProfileId;
  bool get hasKidsPin => _hasKidsPin;

  ViewerProfile get activeProfile {
    return _profiles.cast<ViewerProfile?>().firstWhere(
          (p) => p?.id == _activeProfileId,
          orElse: () => _profiles.isNotEmpty
              ? _profiles.first
              : ViewerProfile(
                  id: ViewerProfile.defaultProfileId,
                  name: 'Chính',
                  avatarColorHex: 0xFFEAB308,
                  isKids: false,
                  createdAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
                ),
        )!;
  }

  bool get isKidsMode => activeProfile.isKids;

  Future<void> load() async {
    var list = await _localDb.listViewerProfiles();
    if (list.isEmpty) {
      final epochZero = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final fallback = ViewerProfile(
        id: ViewerProfile.defaultProfileId,
        name: 'Chính',
        avatarColorHex: 0xFFEAB308,
        isKids: false,
        createdAt: epochZero,
        updatedAt: epochZero,
      );
      await _localDb.upsertViewerProfile(fallback);
      list = [fallback];
    }

    _profiles = list;
    final storedActiveId = await _localDb.getSetting(keyActiveProfileId);
    if (storedActiveId != null && list.any((p) => p.id == storedActiveId)) {
      _activeProfileId = storedActiveId;
    } else {
      _activeProfileId = list.first.id;
    }

    final pinRecord = await _secureStore.read(key: keyKidsPinHash);
    _hasKidsPin = pinRecord != null && pinRecord.contains(':');
    _loaded = true;
    notifyListeners();
  }

  Future<String?> readKidsPinHash() => _secureStore.read(key: keyKidsPinHash);

  Future<void> applyCloudPinHash(String? hash) async {
    final trimmed = hash?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      await _secureStore.delete(key: keyKidsPinHash);
      _hasKidsPin = false;
    } else {
      await _secureStore.write(key: keyKidsPinHash, value: trimmed);
      _hasKidsPin = trimmed.contains(':');
    }
    notifyListeners();
  }

  Future<ViewerProfile> createProfile({
    required String name,
    required bool isKids,
    int avatarColorHex = 0xFFEAB308,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Tên hồ sơ không được để trống.');
    }
    if (trimmed.length > 32) {
      throw ArgumentError('Tên hồ sơ tối đa 32 ký tự.');
    }
    final profile = ViewerProfile(
      id: _uuid.v4(),
      name: trimmed,
      avatarColorHex: avatarColorHex,
      isKids: isKids,
      createdAt: DateTime.now().toUtc(),
    );
    await _localDb.upsertViewerProfile(profile);
    _profiles = await _localDb.listViewerProfiles();
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(_pushRemoteProfile(profile));
    }
    return profile;
  }

  Future<ViewerProfile> updateProfile(
    ViewerProfile profile, {
    String? name,
    bool? isKids,
    int? avatarColorHex,
    String? pin,
  }) async {
    if (profile.isKids && isKids == false && _hasKidsPin) {
      final ok = await verifyKidsPin(pin ?? '');
      if (!ok) {
        throw StateError('Mã PIN phụ huynh không chính xác.');
      }
    }
    final trimmed = (name ?? profile.name).trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Tên hồ sơ không được để trống.');
    }
    final updated = profile.copyWith(
      name: trimmed,
      isKids: isKids,
      avatarColorHex: avatarColorHex,
      updatedAt: DateTime.now().toUtc(),
    );
    await _localDb.upsertViewerProfile(updated);
    _profiles = await _localDb.listViewerProfiles();
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(_pushRemoteProfile(updated));
    }
    return updated;
  }

  Future<void> deleteProfile(String profileId, {String? pin}) async {
    if (profileId == ViewerProfile.defaultProfileId) {
      throw StateError('Không thể xóa hồ sơ mặc định.');
    }
    if (isKidsMode && _hasKidsPin) {
      final ok = await verifyKidsPin(pin ?? '');
      if (!ok) {
        throw StateError('Vui lòng nhập đúng mã PIN phụ huynh.');
      }
    }
    await _localDb.deleteViewerProfile(profileId);
    _profiles = await _localDb.listViewerProfiles();
    final activeChanged = _activeProfileId == profileId;
    if (activeChanged) {
      _activeProfileId = ViewerProfile.defaultProfileId;
      await _localDb.setSetting(keyActiveProfileId, _activeProfileId);
      await _bumpSettingsUpdatedAt();
    }
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(
        _deleteRemoteProfile(
          profileId,
          nextActiveProfileId: activeChanged ? _activeProfileId : null,
        ),
      );
    }
  }

  Future<void> switchProfile(String profileId, {String? pin}) async {
    if (!_loaded) {
      await load();
    }
    final target = _profiles.cast<ViewerProfile?>().firstWhere(
          (p) => p?.id == profileId,
          orElse: () => null,
        );
    if (target == null) {
      throw StateError('Không tìm thấy hồ sơ.');
    }
    if (target.id == _activeProfileId) return;

    if (activeProfile.isKids && !target.isKids && _hasKidsPin) {
      final ok = await verifyKidsPin(pin ?? '');
      if (!ok) {
        throw StateError('Mã PIN phụ huynh không chính xác.');
      }
    }

    _activeProfileId = target.id;
    await _localDb.setSetting(keyActiveProfileId, _activeProfileId);
    await _bumpSettingsUpdatedAt();
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(_pushRemoteActiveProfileId(_activeProfileId));
    }
  }

  Future<void> setKidsPin(String pin) async {
    final trimmed = pin.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(trimmed)) {
      throw ArgumentError('Mã PIN phải gồm đúng 4 chữ số.');
    }
    final random = Random.secure();
    final saltBytes = List<int>.generate(16, (_) => random.nextInt(256));
    final salt = base64UrlEncode(saltBytes);
    final hash = await _hashPin(salt, trimmed);
    final encodedPin = '$salt:$hash';
    await _secureStore.write(key: keyKidsPinHash, value: encodedPin);
    await _bumpSettingsUpdatedAt();
    _hasKidsPin = true;
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(_pushRemoteKidsPinHash(encodedPin));
    }
  }

  Future<void> clearKidsPin(String currentPin) async {
    if (!_hasKidsPin) return;
    final ok = await verifyKidsPin(currentPin);
    if (!ok) {
      throw StateError('Mã PIN hiện tại không chính xác.');
    }
    await _secureStore.delete(key: keyKidsPinHash);
    await _bumpSettingsUpdatedAt();
    _hasKidsPin = false;
    notifyListeners();
    if (_canSyncRemote) {
      unawaited(_pushRemoteKidsPinHash(null));
    }
  }

  Future<void> _bumpSettingsUpdatedAt() {
    return _localDb.setSetting(
      SettingsRepository.settingsUpdatedAtKey,
      DateTime.now().toUtc().toIso8601String(),
    );
  }

  Future<bool> verifyKidsPin(String pin) async {
    final stored = await _secureStore.read(key: keyKidsPinHash);
    if (stored == null || !stored.contains(':')) {
      return true;
    }
    final idx = stored.indexOf(':');
    final salt = stored.substring(0, idx);
    final expectedHash = stored.substring(idx + 1);
    final actualHash = await _hashPin(salt, pin.trim());
    return actualHash == expectedHash;
  }

  Future<String> _hashPin(String salt, String pin) async {
    final digest = await Sha256().hash(utf8.encode('$salt:$pin'));
    return base64UrlEncode(digest.bytes);
  }

  Future<void> _pushRemoteProfile(ViewerProfile profile) async {
    try {
      await _apiClient!.putJson(
        '/v1/activity/profiles/${Uri.encodeComponent(profile.id)}',
        body: {
          'name': profile.name,
          'avatarColorHex': profile.avatarColorHex,
          'isKids': profile.isKids,
          'createdAt': profile.createdAt.toUtc().toIso8601String(),
          'updatedAt': profile.updatedAt.toUtc().toIso8601String(),
        },
      );
    } catch (_) {}
  }

  Future<void> _deleteRemoteProfile(
    String profileId, {
    String? nextActiveProfileId,
  }) async {
    try {
      await _apiClient!.deleteJson(
        '/v1/activity/profiles/${Uri.encodeComponent(profileId)}',
      );
      if (nextActiveProfileId != null) {
        await _pushRemoteActiveProfileId(nextActiveProfileId);
      }
    } catch (_) {}
  }

  Future<void> _pushRemoteActiveProfileId(String profileId) async {
    try {
      await _apiClient!.putJson(
        '/v1/activity/settings',
        body: {'activeProfileId': profileId},
      );
    } catch (_) {}
  }

  Future<void> _pushRemoteKidsPinHash(String? pinHash) async {
    try {
      await _apiClient!.putJson(
        '/v1/activity/settings',
        body: {'kidsPinHash': pinHash},
      );
    } catch (_) {}
  }
}
