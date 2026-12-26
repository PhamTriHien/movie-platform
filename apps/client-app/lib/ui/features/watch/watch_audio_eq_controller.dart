import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../domain/models/app_settings.dart';
import '../../../player/app_player_engine.dart';

class AudioEqPreset {
  const AudioEqPreset({
    required this.id,
    required this.label,
    required this.gainsDb,
  });

  final String id;
  final String label;
  final List<double> gainsDb;
}

class WatchAudioEqController extends ChangeNotifier {
  WatchAudioEqController({
    required this._playerEngine,
    this._onPersistEqGains,
  });

  static const List<String> bandLabels = <String>[
    '60Hz',
    '230Hz',
    '910Hz',
    '3.6kHz',
    '14kHz',
  ];

  static const AudioEqPreset presetFlat = AudioEqPreset(
    id: 'flat',
    label: 'Phẳng',
    gainsDb: <double>[0.0, 0.0, 0.0, 0.0, 0.0],
  );

  static const AudioEqPreset presetDialogue = AudioEqPreset(
    id: 'dialogue',
    label: 'Lời thoại rõ',
    gainsDb: <double>[-2.0, 1.0, 4.5, 4.0, 1.5],
  );

  static const AudioEqPreset presetCinema = AudioEqPreset(
    id: 'cinema',
    label: 'Rạp phim',
    gainsDb: <double>[4.5, 2.0, 0.0, 2.5, 3.5],
  );

  static const AudioEqPreset presetDeepBass = AudioEqPreset(
    id: 'deep_bass',
    label: 'Bass sâu',
    gainsDb: <double>[6.5, 4.0, 0.5, -0.5, 1.0],
  );

  static const List<AudioEqPreset> presets = <AudioEqPreset>[
    presetFlat,
    presetDialogue,
    presetCinema,
    presetDeepBass,
  ];

  final AppPlayerEngine _playerEngine;
  final void Function(List<double> gainsDb, {required bool immediate})?
      _onPersistEqGains;

  final ValueNotifier<bool> audioOnlyNotifier = ValueNotifier<bool>(false);
  bool get isAudioOnlyMode => audioOnlyNotifier.value;

  List<double> _eqGainsDb =
      List<double>.from(AppSettings.defaultAudioEqGainsDb);
  List<double> get eqGainsDb => List<double>.unmodifiable(_eqGainsDb);

  bool _disposed = false;

  bool get isFlat => _eqGainsDb.every((g) => g.abs() < 0.05);

  String? get activePresetId {
    for (final preset in presets) {
      if (_gainsEqual(_eqGainsDb, preset.gainsDb)) {
        return preset.id;
      }
    }
    return null;
  }

  static List<double> _normalizeBands(List<double> raw) {
    final result = List<double>.filled(AppSettings.audioEqBandCount, 0.0);
    for (var i = 0; i < AppSettings.audioEqBandCount; i++) {
      if (i < raw.length && raw[i].isFinite) {
        result[i] = raw[i].clamp(-12.0, 12.0).toDouble();
      }
    }
    return result;
  }

  static bool _gainsEqual(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if ((a[i] - b[i]).abs() > 0.05) return false;
    }
    return true;
  }

  Future<void> initializeFromSettings(List<double> gainsDb) async {
    if (_disposed) return;
    _eqGainsDb = _normalizeBands(gainsDb);
    if (!isFlat) {
      await _playerEngine
          .setEqualizerBands(List<double>.unmodifiable(_eqGainsDb));
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  void syncFromSettings(List<double> gainsDb) {
    if (_disposed) return;
    final normalized = _normalizeBands(gainsDb);
    if (_gainsEqual(_eqGainsDb, normalized)) return;
    _eqGainsDb = normalized;
    unawaited(
      _playerEngine.setEqualizerBands(List<double>.unmodifiable(_eqGainsDb)),
    );
    notifyListeners();
  }

  Future<void> setAudioOnlyMode(bool enabled) async {
    if (_disposed || audioOnlyNotifier.value == enabled) return;
    audioOnlyNotifier.value = enabled;
    await _playerEngine.setVideoTrackDisabled(enabled);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> toggleAudioOnlyMode() => setAudioOnlyMode(!isAudioOnlyMode);

  Future<void> setBandGain(int bandIndex, double gainDb) async {
    if (_disposed ||
        bandIndex < 0 ||
        bandIndex >= AppSettings.audioEqBandCount ||
        !gainDb.isFinite) {
      return;
    }
    final snapped = ((gainDb * 2).round() / 2.0).clamp(-12.0, 12.0).toDouble();
    if ((_eqGainsDb[bandIndex] - snapped).abs() < 0.01) return;
    final next = List<double>.from(_eqGainsDb);
    next[bandIndex] = snapped;
    _eqGainsDb = next;
    final snapshot = List<double>.unmodifiable(_eqGainsDb);
    await _playerEngine.setEqualizerBands(snapshot);
    _onPersistEqGains?.call(snapshot, immediate: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> applyPreset(AudioEqPreset preset) async {
    if (_disposed) return;
    _eqGainsDb = _normalizeBands(preset.gainsDb);
    final snapshot = List<double>.unmodifiable(_eqGainsDb);
    await _playerEngine.setEqualizerBands(snapshot);
    _onPersistEqGains?.call(snapshot, immediate: true);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> resetEq() => applyPreset(presetFlat);

  @override
  void dispose() {
    _disposed = true;
    audioOnlyNotifier.dispose();
    super.dispose();
  }
}
