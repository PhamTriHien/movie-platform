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
  });

  final int index;
  final double startSeconds;
  final double endSeconds;
  final String text;

  factory AiDubCue.fromJson(Map<String, dynamic> json) {
    return AiDubCue(
      index: (json['index'] as num?)?.toInt() ?? 0,
      startSeconds: (json['startSeconds'] as num?)?.toDouble() ?? 0.0,
      endSeconds: (json['endSeconds'] as num?)?.toDouble() ?? 0.0,
      text: json['text']?.toString() ?? '',
    );
  }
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
