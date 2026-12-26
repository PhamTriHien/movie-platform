import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/repositories/playback_repository.dart';
import '../../../domain/models/playback_models.dart';
import '../../../player/app_player_engine.dart';
import 'watch_moment_storage.dart';

class WatchMomentsController extends ChangeNotifier {
  WatchMomentsController({
    required this._playbackRepository,
    required this._playerEngine,
  });

  final PlaybackRepository _playbackRepository;
  final AppPlayerEngine _playerEngine;

  final ValueNotifier<List<TimestampMoment>> momentsNotifier =
      ValueNotifier<List<TimestampMoment>>(const <TimestampMoment>[]);

  List<TimestampMoment> get moments => momentsNotifier.value;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _isSaving = false;
  bool get isSaving => _isSaving;

  String? _currentEpisodeId;
  String? get currentEpisodeId => _currentEpisodeId;

  int _loadEpoch = 0;
  bool _disposed = false;

  Future<void> loadForEpisode({
    required String episodeId,
    String? titleSlug,
  }) async {
    final cleanEpisodeId = episodeId.trim();
    if (_disposed || cleanEpisodeId.isEmpty) return;
    final epoch = ++_loadEpoch;
    _currentEpisodeId = cleanEpisodeId;
    _isLoading = true;
    notifyListeners();
    try {
      final loaded = await _playbackRepository.listTimestampMoments(
        episodeId: cleanEpisodeId,
        titleSlug: titleSlug,
      );
      if (_disposed || epoch != _loadEpoch) return;
      final sorted = List<TimestampMoment>.from(loaded)
        ..sort((a, b) {
          final byPos = a.positionSeconds.compareTo(b.positionSeconds);
          if (byPos != 0) return byPos;
          return a.createdAt.compareTo(b.createdAt);
        });
      momentsNotifier.value = List<TimestampMoment>.unmodifiable(sorted);
    } catch (_) {
      if (_disposed || epoch != _loadEpoch) return;
      momentsNotifier.value = const <TimestampMoment>[];
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<TimestampMoment?> captureAndSaveMoment({
    required String episodeId,
    required String titleSlug,
    required String titleName,
    String? episodeLabel,
    int? positionSeconds,
    String? note,
  }) async {
    final cleanEpisodeId = episodeId.trim();
    final cleanSlug = titleSlug.trim();
    if (_disposed || _isSaving || cleanEpisodeId.isEmpty || cleanSlug.isEmpty) {
      return null;
    }
    final resolvedPositionSeconds =
        positionSeconds ?? _playerEngine.currentSnapshot.position.inSeconds;
    _isSaving = true;
    notifyListeners();
    String? thumbnailPath;
    try {
      final momentId =
          'moment-${DateTime.now().microsecondsSinceEpoch}-${cleanEpisodeId.hashCode.abs()}';
      if (supportsMomentSnapshotStorage) {
        Uint8List? snapshotBytes;
        try {
          snapshotBytes = await _playerEngine.captureFrame();
        } catch (_) {
          snapshotBytes = null;
        }
        if (_disposed) return null;

        if (snapshotBytes != null && snapshotBytes.isNotEmpty) {
          thumbnailPath =
              await saveMomentSnapshotBytes(momentId, snapshotBytes);
        }
        if (_disposed) {
          if (thumbnailPath != null) {
            unawaited(deleteMomentSnapshotFile(thumbnailPath));
          }
          return null;
        }
      }

      final cleanNote = note?.trim();
      final cleanEpLabel = episodeLabel?.trim();
      final moment = TimestampMoment(
        id: momentId,
        episodeId: cleanEpisodeId,
        titleSlug: cleanSlug,
        titleName: titleName.trim().isNotEmpty ? titleName.trim() : cleanSlug,
        episodeLabel:
            (cleanEpLabel != null && cleanEpLabel.isNotEmpty) ? cleanEpLabel : null,
        positionSeconds:
            resolvedPositionSeconds < 0 ? 0 : resolvedPositionSeconds,
        note: (cleanNote != null && cleanNote.isNotEmpty) ? cleanNote : null,
        thumbnailPath: thumbnailPath,
        createdAt: DateTime.now().toUtc(),
      );

      try {
        await _playbackRepository.saveTimestampMoment(moment);
      } catch (_) {
        if (thumbnailPath != null) {
          unawaited(deleteMomentSnapshotFile(thumbnailPath));
        }
        rethrow;
      }
      if (_disposed) return moment;

      if (_currentEpisodeId == null || _currentEpisodeId == cleanEpisodeId) {
        _currentEpisodeId = cleanEpisodeId;
        final updated = <TimestampMoment>[
          ...momentsNotifier.value.where((m) => m.id != moment.id),
          moment,
        ]..sort((a, b) {
            final byPos = a.positionSeconds.compareTo(b.positionSeconds);
            if (byPos != 0) return byPos;
            return a.createdAt.compareTo(b.createdAt);
          });
        momentsNotifier.value = List<TimestampMoment>.unmodifiable(updated);
      }
      return moment;
    } finally {
      if (!_disposed) {
        _isSaving = false;
        notifyListeners();
      }
    }
  }

  Future<void> deleteMoment(String id) async {
    final cleanId = id.trim();
    if (_disposed || cleanId.isEmpty) return;
    final existing = momentsNotifier.value.cast<TimestampMoment?>().firstWhere(
          (m) => m?.id == cleanId,
          orElse: () => null,
        );
    var thumbnailPath = existing?.thumbnailPath?.trim();
    if (thumbnailPath == null || thumbnailPath.isEmpty) {
      try {
        thumbnailPath =
            (await _playbackRepository.getTimestampMomentThumbnailPath(cleanId))
                ?.trim();
      } catch (_) {
        thumbnailPath = null;
      }
    }
    await _playbackRepository.deleteTimestampMoment(cleanId);
    if (thumbnailPath != null && thumbnailPath.isNotEmpty) {
      unawaited(deleteMomentSnapshotFile(thumbnailPath));
    }
    if (_disposed) return;
    momentsNotifier.value = List<TimestampMoment>.unmodifiable(
      momentsNotifier.value.where((m) => m.id != cleanId),
    );
    notifyListeners();
  }

  void clear() {
    if (_disposed) return;
    _loadEpoch += 1;
    _currentEpisodeId = null;
    _isLoading = false;
    if (momentsNotifier.value.isNotEmpty) {
      momentsNotifier.value = const <TimestampMoment>[];
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _loadEpoch += 1;
    momentsNotifier.dispose();
    super.dispose();
  }
}
