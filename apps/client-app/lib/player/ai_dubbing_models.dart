import '../domain/models/title_models.dart';

const double kDefaultAiDubSpeechRate = 1.0;
const List<double> kAiDubSpeechRatePresets = [1.0, 1.25, 1.5, 1.75, 2.0];

enum AiDubVoiceProfile {
  female('female', 'Nữ Truyền Cảm', 1.00, true),
  male('male', 'Nam Trầm Ấm', 1.00, true),
  femaleGentle('female_gentle', 'Nữ Dịu Dàng', 0.96, true),
  maleNarrator('male_narrator', 'Nam Thuyết Minh', 1.04, true),
  femaleStory('female_story', 'Nữ Kể Chuyện', 0.97, true),
  maleYouth('male_youth', 'Nam Trẻ Trung', 1.04, true),
  narrator('narrator', 'Nữ Review Nhanh', 1.12, true),
  maleAction('male_action', 'Nam Kịch Tính', 1.10, true);

  const AiDubVoiceProfile(
    this.id,
    this.label,
    this.speedBias,
    this.preservePitch,
  );

  final String id;
  final String label;
  final double speedBias;
  final bool preservePitch;
  double get rate => speedBias;

  static AiDubVoiceProfile? fromId(String? rawId) {
    final normalized = rawId?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final voice in AiDubVoiceProfile.values) {
      if (voice.id == normalized) return voice;
    }
    return switch (normalized) {
      'female_review' => AiDubVoiceProfile.narrator,
      'male_dramatic' => AiDubVoiceProfile.maleAction,
      _ => null,
    };
  }
}

enum AiDubState {
  idle,
  loading,
  active,
  noSubtitles,
  error,
}

class AiDubCue {
  const AiDubCue({
    required this.index,
    required this.startSeconds,
    required this.endSeconds,
    required this.text,
    this.speakerId,
    this.speakerName,
    this.gender,
    this.suggestedVoiceId,
  });

  final int index;
  final double startSeconds;
  final double endSeconds;
  final String text;
  final String? speakerId;
  final String? speakerName;
  final String? gender;
  final String? suggestedVoiceId;

  factory AiDubCue.fromJson(Map<String, dynamic> json) {
    String? readOptional(String primaryKey, [String? fallbackKey]) {
      final primary = json[primaryKey]?.toString().trim();
      if (primary != null && primary.isNotEmpty) return primary;
      if (fallbackKey != null) {
        final fallback = json[fallbackKey]?.toString().trim();
        if (fallback != null && fallback.isNotEmpty) return fallback;
      }
      return null;
    }

    final rawGender = readOptional('gender')?.toLowerCase();
    return AiDubCue(
      index: (json['index'] as num?)?.toInt() ?? 0,
      startSeconds: (json['startSeconds'] as num?)?.toDouble() ?? 0.0,
      endSeconds: (json['endSeconds'] as num?)?.toDouble() ?? 0.0,
      text: json['text']?.toString() ?? '',
      speakerId: readOptional('speakerId', 'speaker'),
      speakerName: readOptional('speakerName'),
      gender: rawGender,
      suggestedVoiceId: readOptional('suggestedVoiceId', 'suggestedVoice'),
    );
  }
}

const List<AiDubVoiceProfile> _kMaleDubVoices = <AiDubVoiceProfile>[
  AiDubVoiceProfile.male,
  AiDubVoiceProfile.maleNarrator,
  AiDubVoiceProfile.maleYouth,
  AiDubVoiceProfile.maleAction,
];

const List<AiDubVoiceProfile> _kFemaleDubVoices = <AiDubVoiceProfile>[
  AiDubVoiceProfile.female,
  AiDubVoiceProfile.femaleGentle,
  AiDubVoiceProfile.femaleStory,
  AiDubVoiceProfile.narrator,
];

const List<AiDubVoiceProfile> _kAllDubVoices = <AiDubVoiceProfile>[
  AiDubVoiceProfile.female,
  AiDubVoiceProfile.male,
  AiDubVoiceProfile.femaleGentle,
  AiDubVoiceProfile.maleYouth,
  AiDubVoiceProfile.femaleStory,
  AiDubVoiceProfile.maleNarrator,
  AiDubVoiceProfile.narrator,
  AiDubVoiceProfile.maleAction,
];

final RegExp _kSpeakerNumberRegex = RegExp(r'^spk_(\d+)$', caseSensitive: false);

int _deterministicVoiceIndex(String speakerId, int poolLength) {
  final match = _kSpeakerNumberRegex.firstMatch(speakerId);
  if (match != null) {
    final parsed = int.tryParse(match.group(1) ?? '');
    if (parsed != null && parsed > 0) {
      return (parsed - 1) % poolLength;
    }
  }
  var hash = 0x811c9dc5;
  final units = speakerId.toLowerCase().codeUnits;
  for (final unit in units) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0x7fffffff;
  }
  return hash % poolLength;
}

AiDubVoiceProfile resolveVoiceForCue({
  required AiDubCue cue,
  required AiDubVoiceProfile fallbackVoice,
  required bool multiSpeakerEnabled,
  Map<String, AiDubVoiceProfile> speakerOverrides = const {},
}) {
  if (!multiSpeakerEnabled) return fallbackVoice;

  final speakerId = cue.speakerId?.trim();
  if (speakerId != null && speakerId.isNotEmpty) {
    final override = speakerOverrides[speakerId] ??
        speakerOverrides[speakerId.toLowerCase()];
    if (override != null) return override;
  }

  final suggested = AiDubVoiceProfile.fromId(cue.suggestedVoiceId);
  if (suggested != null) return suggested;

  final gender = cue.gender?.trim().toLowerCase();
  final isMale = gender == 'male' || gender == 'nam' || gender == 'm';
  final isFemale = gender == 'female' || gender == 'nu' || gender == 'nữ' || gender == 'f';

  if (isMale) {
    if (speakerId == null || speakerId.isEmpty) {
      return _kMaleDubVoices.contains(fallbackVoice)
          ? fallbackVoice
          : _kMaleDubVoices.first;
    }
    return _kMaleDubVoices[
        _deterministicVoiceIndex(speakerId, _kMaleDubVoices.length)];
  }

  if (isFemale) {
    if (speakerId == null || speakerId.isEmpty) {
      return _kFemaleDubVoices.contains(fallbackVoice)
          ? fallbackVoice
          : _kFemaleDubVoices.first;
    }
    return _kFemaleDubVoices[
        _deterministicVoiceIndex(speakerId, _kFemaleDubVoices.length)];
  }

  if (speakerId == null || speakerId.isEmpty) {
    return fallbackVoice;
  }

  return _kAllDubVoices[
      _deterministicVoiceIndex(speakerId, _kAllDubVoices.length)];
}

String displaySpeakerLabel(AiDubCue cue) {
  final name = cue.speakerName?.trim();
  if (name != null && name.isNotEmpty) {
    return name;
  }
  final speakerId = cue.speakerId?.trim();
  if (speakerId == null || speakerId.isEmpty) {
    return '';
  }
  final match = _kSpeakerNumberRegex.firstMatch(speakerId);
  if (match != null) {
    return 'Nhân vật ${match.group(1)}';
  }
  return speakerId;
}

class AiSubtitleJobSnapshot {
  const AiSubtitleJobSnapshot({
    required this.jobId,
    required this.status,
    required this.language,
    required this.revision,
    required this.cueCount,
    required this.processedSeconds,
    required this.durationSeconds,
    this.coveredRanges = const [],
    this.error,
    this.track,
    this.cues = const [],
    this.cuesUnchanged = false,
  });

  final String jobId;
  final String status;
  final String language;
  final int revision;
  final int cueCount;
  final int processedSeconds;
  final int durationSeconds;
  final List<List<double>> coveredRanges;
  final String? error;
  final SubtitleTrack? track;
  final List<AiDubCue> cues;
  final bool cuesUnchanged;

  bool get isTerminal =>
      status == 'completed' || status == 'error' || status == 'paused';
  bool get isProcessing => status == 'processing' || status == 'ready';
  double? get progress {
    if (durationSeconds <= 0) return null;
    return (processedSeconds / durationSeconds).clamp(0.0, 1.0).toDouble();
  }

  bool coversSecond(double sec) {
    for (final range in coveredRanges) {
      if (range.length >= 2 && sec >= range[0] - 0.5 && sec <= range[1] + 0.5) {
        return true;
      }
    }
    return false;
  }

  factory AiSubtitleJobSnapshot.fromJson(Map<String, dynamic> json) {
    final rawTrack = json['track'];
    final rawCues = (json['cues'] as List<dynamic>?) ?? const [];
    final rawRanges = (json['coveredRanges'] as List<dynamic>?) ?? const [];
    final parsedRanges = <List<double>>[];
    for (final item in rawRanges) {
      if (item is List && item.length >= 2) {
        final s = (item[0] as num?)?.toDouble();
        final e = (item[1] as num?)?.toDouble();
        if (s != null && e != null) {
          parsedRanges.add([s, e]);
        }
      }
    }
    return AiSubtitleJobSnapshot(
      jobId: json['jobId']?.toString() ?? '',
      status: json['status']?.toString() ?? 'processing',
      language: json['language']?.toString() ?? 'und',
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      cueCount: (json['cueCount'] as num?)?.toInt() ?? 0,
      processedSeconds: (json['processedSeconds'] as num?)?.toInt() ?? 0,
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
      coveredRanges: parsedRanges,
      error: json['error']?.toString(),
      track: rawTrack is Map<String, dynamic>
          ? SubtitleTrack.fromJson(rawTrack)
          : null,
      cues: rawCues
          .whereType<Map<String, dynamic>>()
          .map(AiDubCue.fromJson)
          .toList(growable: false),
      cuesUnchanged: json['cuesUnchanged'] == true,
    );
  }
}

class AiDubCuesResult {
  const AiDubCuesResult({
    required this.cues,
    this.track,
    this.progressiveJob,
  });

  final List<AiDubCue> cues;
  final SubtitleTrack? track;
  final AiSubtitleJobSnapshot? progressiveJob;
}
