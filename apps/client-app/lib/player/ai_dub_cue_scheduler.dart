import 'ai_dubbing_models.dart';

abstract final class AiDubCueScheduler {
  static double computeMaxCueDuration(List<AiDubCue> cues) {
    var maxDuration = 0.0;
    for (final cue in cues) {
      if (!cue.startSeconds.isFinite || !cue.endSeconds.isFinite) continue;
      final duration = cue.endSeconds - cue.startSeconds;
      if (duration > maxDuration) {
        maxDuration = duration;
      }
    }
    return maxDuration;
  }

  static int lowerBoundCueIndex(
    List<AiDubCue> cues,
    double positionSeconds, {
    required double maxCueDurationSeconds,
    double leadSlackSeconds = 0.15,
  }) {
    if (cues.isEmpty || !positionSeconds.isFinite) return 0;
    final safeMaxDuration =
        maxCueDurationSeconds.isFinite && maxCueDurationSeconds > 0
            ? maxCueDurationSeconds
            : 0.0;
    final safeSlack = leadSlackSeconds.isFinite && leadSlackSeconds > 0
        ? leadSlackSeconds
        : 0.0;
    final threshold = positionSeconds - safeMaxDuration - safeSlack;
    var low = 0;
    var high = cues.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (cues[mid].startSeconds < threshold) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  static int findActiveCueIndex(
    List<AiDubCue> cues,
    double positionSeconds, {
    required double maxCueDurationSeconds,
    double leadInSeconds = 0.18,
    double tailSlackSeconds = 0.25,
    bool Function(int index, AiDubCue cue)? isEligible,
  }) {
    if (cues.isEmpty || !positionSeconds.isFinite) return -1;
    final safeLeadIn = leadInSeconds.isFinite && leadInSeconds >= 0
        ? leadInSeconds
        : 0.0;
    final safeTailSlack = tailSlackSeconds.isFinite && tailSlackSeconds >= 0
        ? tailSlackSeconds
        : 0.0;
    final startIdx = lowerBoundCueIndex(
      cues,
      positionSeconds,
      maxCueDurationSeconds: maxCueDurationSeconds,
      leadSlackSeconds: safeTailSlack,
    );

    int? leadInCandidate;
    int? tailCandidate;
    for (var i = startIdx; i < cues.length; i += 1) {
      final cue = cues[i];
      if (cue.startSeconds > positionSeconds + safeLeadIn) {
        break;
      }
      if (cue.text.trim().isEmpty) continue;
      if (isEligible != null && !isEligible(i, cue)) continue;
      if (positionSeconds > cue.endSeconds + safeTailSlack) continue;

      if (positionSeconds >= cue.startSeconds &&
          positionSeconds <= cue.endSeconds) {
        return i;
      }
      if (cue.startSeconds > positionSeconds) {
        leadInCandidate ??= i;
      } else {
        tailCandidate ??= i;
      }
    }
    return leadInCandidate ?? tailCandidate ?? -1;
  }

  static bool isCueStaleForPlayback(
    AiDubCue cue,
    double currentPositionSeconds, {
    double maxLagPastEndSeconds = 0.45,
  }) {
    if (!currentPositionSeconds.isFinite || !cue.endSeconds.isFinite) {
      return true;
    }
    final safeLag = maxLagPastEndSeconds.isFinite && maxLagPastEndSeconds >= 0
        ? maxLagPastEndSeconds
        : 0.0;
    return currentPositionSeconds > cue.endSeconds + safeLag;
  }

  static double computeEffectiveDubRate({
    required double videoPlaybackSpeed,
    required AiDubVoiceProfile voice,
    double userRateMultiplier = 1.0,
    double minRate = 0.75,
    double maxRate = 2.25,
  }) {
    final safeVideoSpeed = videoPlaybackSpeed.isFinite && videoPlaybackSpeed > 0
        ? videoPlaybackSpeed
        : 1.0;
    final safeUserRate = userRateMultiplier.isFinite && userRateMultiplier > 0
        ? userRateMultiplier
        : 1.0;
    final lower = minRate.isFinite && minRate > 0 ? minRate : 0.75;
    final upper = maxRate.isFinite && maxRate >= lower ? maxRate : lower;
    final raw = safeVideoSpeed * voice.speedBias * safeUserRate;
    return raw.clamp(lower, upper).toDouble();
  }

  static List<AiDubCue> selectPrefetchWindow(
    List<AiDubCue> cues,
    int fromIndex, {
    int count = 3,
  }) {
    if (cues.isEmpty || count <= 0) return const [];
    final start = fromIndex < 0 ? 0 : fromIndex;
    if (start >= cues.length) return const [];
    final selected = <AiDubCue>[];
    for (var i = start; i < cues.length && selected.length < count; i += 1) {
      final cue = cues[i];
      if (cue.text.trim().isEmpty) continue;
      selected.add(cue);
    }
    return List<AiDubCue>.unmodifiable(selected);
  }
}
