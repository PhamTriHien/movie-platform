import '../../core/platform/platform_info.dart';
import 'title_models.dart';

class DrmConfig {
  const DrmConfig({
    required this.scheme,
    required this.licenseUrl,
    required this.drmToken,
  });

  final String scheme;
  final String licenseUrl;
  final String drmToken;

  factory DrmConfig.fromJson(Map<String, dynamic> json) {
    return DrmConfig(
      scheme: json['scheme'] as String,
      licenseUrl: json['licenseUrl'] as String,
      drmToken: json['drmToken'] as String,
    );
  }

  Map<String, dynamic> toJson() => {
        'scheme': scheme,
        'licenseUrl': licenseUrl,
        'drmToken': drmToken,
      };
}

class PlaybackSource {
  const PlaybackSource({
    required this.id,
    required this.label,
    required this.serverName,
    required this.streamType,
    required this.manifestUrl,
    required this.directManifestUrl,
    this.isDefault = false,
    this.healthScore,
    this.latencyMs,
  });

  final String id;
  final String label;
  final String serverName;
  final String streamType;
  final String manifestUrl;
  final String directManifestUrl;
  final bool isDefault;
  final int? healthScore;
  final int? latencyMs;

  bool get isEmbed => streamType.toLowerCase() == 'embed';

  static int? _parseOptInt(Object? raw) {
    if (raw == null) return null;
    if (raw is num) return raw.isFinite ? raw.round() : null;
    return int.tryParse(raw.toString().trim());
  }

  factory PlaybackSource.fromJson(Map<String, dynamic> json) {
    final manifest = json['manifestUrl'] as String? ?? '';
    return PlaybackSource(
      id: json['id']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      serverName: json['serverName']?.toString() ?? '',
      streamType: json['streamType']?.toString() ?? 'hls',
      manifestUrl: manifest,
      directManifestUrl: json['directManifestUrl'] as String? ?? manifest,
      isDefault: (json['isDefault'] as bool?) ?? false,
      healthScore: _parseOptInt(json['healthScore']),
      latencyMs: _parseOptInt(json['latencyMs']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'serverName': serverName,
        'streamType': streamType,
        'manifestUrl': manifestUrl,
        'directManifestUrl': directManifestUrl,
        'isDefault': isDefault,
        if (healthScore != null) 'healthScore': healthScore,
        if (latencyMs != null) 'latencyMs': latencyMs,
      };
}

class SkipMarkers {
  const SkipMarkers({
    this.introStartSeconds,
    this.introEndSeconds,
    this.recapStartSeconds,
    this.recapEndSeconds,
    this.outroStartSeconds,
    this.source,
  });

  final int? introStartSeconds;
  final int? introEndSeconds;
  final int? recapStartSeconds;
  final int? recapEndSeconds;
  final int? outroStartSeconds;
  final String? source;

  bool get hasRecap =>
      recapStartSeconds != null &&
      recapEndSeconds != null &&
      recapStartSeconds! >= 0 &&
      recapEndSeconds! > recapStartSeconds!;

  bool isInRecap(int positionSeconds) =>
      hasRecap &&
      positionSeconds >= recapStartSeconds! &&
      positionSeconds < recapEndSeconds!;

  factory SkipMarkers.fromJson(Map<String, dynamic> json) {
    final rawSource = json['source']?.toString().trim();
    return SkipMarkers(
      introStartSeconds: (json['introStartSeconds'] as num?)?.toInt(),
      introEndSeconds: (json['introEndSeconds'] as num?)?.toInt(),
      recapStartSeconds: (json['recapStartSeconds'] as num?)?.toInt(),
      recapEndSeconds: (json['recapEndSeconds'] as num?)?.toInt(),
      outroStartSeconds: (json['outroStartSeconds'] as num?)?.toInt(),
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
    );
  }

  Map<String, dynamic> toJson() => {
        if (introStartSeconds != null) 'introStartSeconds': introStartSeconds,
        if (introEndSeconds != null) 'introEndSeconds': introEndSeconds,
        if (recapStartSeconds != null) 'recapStartSeconds': recapStartSeconds,
        if (recapEndSeconds != null) 'recapEndSeconds': recapEndSeconds,
        if (outroStartSeconds != null) 'outroStartSeconds': outroStartSeconds,
        if (source != null && source!.isNotEmpty) 'source': source,
      };
}

class StoryBibleEntry {
  const StoryBibleEntry({
    required this.source,
    required this.target,
    this.note = '',
  });

  final String source;
  final String target;
  final String note;

  StoryBibleEntry copyWith({
    String? source,
    String? target,
    String? note,
  }) {
    return StoryBibleEntry(
      source: source ?? this.source,
      target: target ?? this.target,
      note: note ?? this.note,
    );
  }

  factory StoryBibleEntry.fromJson(Map<String, dynamic> json) {
    return StoryBibleEntry(
      source: json['source']?.toString().trim() ?? '',
      target: json['target']?.toString().trim() ?? '',
      note: json['note']?.toString().trim() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'source': source,
        'target': target,
        'note': note,
      };
}

class PlaybackStats {
  const PlaybackStats({
    this.width = 0,
    this.height = 0,
    this.videoCodec,
    this.audioCodec,
    this.bitrateBps = 0,
    this.bufferedAheadMs = 0,
    this.droppedFrames = 0,
    this.fps = 0.0,
  });

  final int width;
  final int height;
  final String? videoCodec;
  final String? audioCodec;
  final int bitrateBps;
  final int bufferedAheadMs;
  final int droppedFrames;
  final double fps;

  String get resolutionLabel =>
      (width > 0 && height > 0) ? '${width}x$height' : '—';

  String get codecLabel {
    final v = videoCodec?.trim() ?? '';
    final a = audioCodec?.trim() ?? '';
    if (v.isNotEmpty && a.isNotEmpty) return '$v / $a';
    if (v.isNotEmpty) return v;
    if (a.isNotEmpty) return a;
    return '—';
  }

  String get bitrateLabel {
    if (bitrateBps <= 0) return '—';
    if (bitrateBps >= 1000000) {
      return '${(bitrateBps / 1000000).toStringAsFixed(2)} Mbps';
    }
    return '${(bitrateBps / 1000).round()} kbps';
  }

  String get fpsLabel => fps > 0 ? '${fps.toStringAsFixed(1)} fps' : '—';

  String get bufferedAheadLabel =>
      '${(bufferedAheadMs / 1000.0).clamp(0.0, 9999.0).toStringAsFixed(1)}s';

  factory PlaybackStats.fromJson(Map<String, dynamic> json) {
    String? cleanCodec(Object? raw) {
      final value = raw?.toString().trim();
      return (value != null && value.isNotEmpty) ? value : null;
    }

    final rawFps = (json['fps'] as num?)?.toDouble() ?? 0.0;
    return PlaybackStats(
      width: ((json['width'] as num?)?.toInt() ?? 0).clamp(0, 16384),
      height: ((json['height'] as num?)?.toInt() ?? 0).clamp(0, 16384),
      videoCodec: cleanCodec(json['videoCodec']),
      audioCodec: cleanCodec(json['audioCodec']),
      bitrateBps: ((json['bitrateBps'] as num?)?.toInt() ?? 0).clamp(0, 1 << 30),
      bufferedAheadMs:
          ((json['bufferedAheadMs'] as num?)?.toInt() ?? 0).clamp(0, 1 << 30),
      droppedFrames:
          ((json['droppedFrames'] as num?)?.toInt() ?? 0).clamp(0, 1 << 30),
      fps: rawFps.isFinite && rawFps > 0 ? rawFps : 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'width': width,
        'height': height,
        if (videoCodec != null) 'videoCodec': videoCodec,
        if (audioCodec != null) 'audioCodec': audioCodec,
        'bitrateBps': bitrateBps,
        'bufferedAheadMs': bufferedAheadMs,
        'droppedFrames': droppedFrames,
        'fps': fps,
      };
}

class SubtitleCue {
  const SubtitleCue({
    required this.index,
    required this.startSeconds,
    required this.endSeconds,
    required this.text,
  });

  final int index;
  final double startSeconds;
  final double endSeconds;
  final String text;
}

final RegExp _cueTimeRangeRegex = RegExp(
  r'((?:\d{1,3}:)?\d{2}:\d{2}[,.]\d{1,3})\s*-->\s*((?:\d{1,3}:)?\d{2}:\d{2}[,.]\d{1,3})',
);
final RegExp _cueBlockSplitRegex = RegExp(r'\n\s*\n+');
final RegExp _assTagRegex = RegExp(r'\{[^}]*\}');
final RegExp _htmlTagRegex = RegExp(r'<[^>]+>');

double? _parseSubtitleTimestampSeconds(String raw) {
  final normalized = raw.trim().replaceAll(',', '.');
  final parts = normalized.split(':');
  if (parts.length != 2 && parts.length != 3) return null;
  final hours = parts.length == 3 ? int.tryParse(parts[0]) : 0;
  final minutes = int.tryParse(parts[parts.length - 2]);
  final secParts = parts.last.split('.');
  if (hours == null || minutes == null || secParts.length != 2) return null;
  final seconds = int.tryParse(secParts[0]);
  final msStr = secParts[1].padRight(3, '0').substring(0, 3);
  final millis = int.tryParse(msStr);
  if (seconds == null || millis == null) return null;
  return (hours * 3600 + minutes * 60 + seconds) + (millis / 1000.0);
}

double? _parseAssTimestampSeconds(String raw) {
  final parts = raw.trim().split(':');
  if (parts.length != 3) return null;
  final hours = int.tryParse(parts[0]);
  final minutes = int.tryParse(parts[1]);
  final secParts = parts[2].split('.');
  final seconds = int.tryParse(secParts[0]);
  if (hours == null || minutes == null || seconds == null) return null;
  final centisStr = secParts.length > 1
      ? secParts[1].padRight(2, '0').substring(0, 2)
      : '00';
  final centis = int.tryParse(centisStr) ?? 0;
  return (hours * 3600 + minutes * 60 + seconds) + (centis / 100.0);
}

String _cleanSubtitleCueText(String raw) {
  return raw
      .replaceAll(_assTagRegex, '')
      .replaceAll(_htmlTagRegex, '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .join('\n')
      .trim();
}

List<SubtitleCue> parseSubtitleCues(String rawText) {
  if (rawText.trim().isEmpty) return const [];
  final normalized = rawText
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');

  final rawCues = <({double start, double end, String text})>[];
  final isAss = normalized.contains('[Events]') ||
      normalized.split('\n').any(
            (line) => line.trimLeft().toLowerCase().startsWith('dialogue:'),
          );

  if (isAss) {
    var inEvents = false;
    var startCol = 1;
    var endCol = 2;
    var textCol = 9;
    for (final rawLine in normalized.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('[') && line.endsWith(']')) {
        inEvents = line.toLowerCase() == '[events]';
        continue;
      }
      if (!inEvents) continue;
      if (line.toLowerCase().startsWith('format:')) {
        final cols = line
            .substring(line.indexOf(':') + 1)
            .split(',')
            .map((c) => c.trim().toLowerCase())
            .toList(growable: false);
        final sIdx = cols.indexOf('start');
        final eIdx = cols.indexOf('end');
        final tIdx = cols.indexOf('text');
        if (sIdx >= 0) startCol = sIdx;
        if (eIdx >= 0) endCol = eIdx;
        if (tIdx >= 0) textCol = tIdx;
        continue;
      }
      if (line.toLowerCase().startsWith('dialogue:')) {
        final payload = line.substring(line.indexOf(':') + 1).trimLeft();
        final parts = <String>[];
        var cursor = 0;
        for (var i = 0; i < textCol; i += 1) {
          final comma = payload.indexOf(',', cursor);
          if (comma < 0) break;
          parts.add(payload.substring(cursor, comma));
          cursor = comma + 1;
        }
        parts.add(payload.substring(cursor));
        if (parts.length <= textCol ||
            parts.length <= startCol ||
            parts.length <= endCol) {
          continue;
        }
        final startSec = _parseAssTimestampSeconds(parts[startCol]);
        final endSec = _parseAssTimestampSeconds(parts[endCol]);
        if (startSec == null || endSec == null || endSec < startSec) continue;
        final body = parts[textCol]
            .replaceAll(r'\N', '\n')
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\h', ' ');
        final clean = _cleanSubtitleCueText(body);
        if (clean.isNotEmpty) {
          rawCues.add((start: startSec, end: endSec, text: clean));
        }
      }
    }
  } else {
    for (final block in normalized.split(_cueBlockSplitRegex)) {
      final lines = block
          .split('\n')
          .map((l) => l.trimRight())
          .skipWhile((l) => l.trim().isEmpty)
          .toList(growable: false);
      if (lines.isEmpty) continue;
      var timeLineIdx = -1;
      final limit = lines.length < 3 ? lines.length : 3;
      for (var i = 0; i < limit; i += 1) {
        if (_cueTimeRangeRegex.hasMatch(lines[i])) {
          timeLineIdx = i;
          break;
        }
      }
      if (timeLineIdx < 0) continue;
      final head = lines.first.trim().toUpperCase();
      if (timeLineIdx == 0 &&
          (head.startsWith('WEBVTT') ||
              head.startsWith('NOTE') ||
              head.startsWith('STYLE') ||
              head.startsWith('REGION'))) {
        continue;
      }
      final match = _cueTimeRangeRegex.firstMatch(lines[timeLineIdx]);
      if (match == null) continue;
      final startSec = _parseSubtitleTimestampSeconds(match.group(1)!);
      final endSec = _parseSubtitleTimestampSeconds(match.group(2)!);
      if (startSec == null || endSec == null || endSec < startSec) continue;
      final clean =
          _cleanSubtitleCueText(lines.skip(timeLineIdx + 1).join('\n'));
      if (clean.isNotEmpty) {
        rawCues.add((start: startSec, end: endSec, text: clean));
      }
    }
  }

  rawCues.sort((a, b) => a.start.compareTo(b.start));
  return [
    for (var i = 0; i < rawCues.length; i += 1)
      SubtitleCue(
        index: i,
        startSeconds: rawCues[i].start,
        endSeconds: rawCues[i].end,
        text: rawCues[i].text,
      ),
  ];
}

String? findActiveSubtitleCueText(
  List<SubtitleCue> cues,
  double effectiveSeconds, {
  double? maxCueDurationSeconds,
}) {
  if (cues.isEmpty) return null;
  var maxDur = maxCueDurationSeconds ?? 0.0;
  if (maxCueDurationSeconds == null) {
    for (final cue in cues) {
      final dur = cue.endSeconds - cue.startSeconds;
      if (dur > maxDur) maxDur = dur;
    }
  }
  final threshold = effectiveSeconds - maxDur - 0.05;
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
  final matched = <String>[];
  for (var i = low; i < cues.length; i += 1) {
    final cue = cues[i];
    if (cue.startSeconds > effectiveSeconds) break;
    if (effectiveSeconds <= cue.endSeconds) {
      matched.add(cue.text);
    }
  }
  if (matched.isEmpty) return null;
  return matched.join('\n');
}

class TrickplayCue {
  const TrickplayCue({
    required this.startSeconds,
    required this.endSeconds,
    required this.sheetUrl,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double startSeconds;
  final double endSeconds;
  final String sheetUrl;
  final int x;
  final int y;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TrickplayCue &&
        other.startSeconds == startSeconds &&
        other.endSeconds == endSeconds &&
        other.sheetUrl == sheetUrl &&
        other.x == x &&
        other.y == y &&
        other.width == width &&
        other.height == height;
  }

  @override
  int get hashCode =>
      Object.hash(startSeconds, endSeconds, sheetUrl, x, y, width, height);
}

final RegExp _trickplayXywhRegex = RegExp(
  r'^([^#]+?)#xywh=\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*$',
  caseSensitive: false,
);

List<TrickplayCue> parseTrickplayVtt(String vttContent, String vttUrl) {
  if (vttContent.trim().isEmpty) return const <TrickplayCue>[];
  final normalized = vttContent
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final baseUri = Uri.tryParse(vttUrl.trim());
  final cues = <TrickplayCue>[];

  for (final block in normalized.split(_cueBlockSplitRegex)) {
    final lines = block
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) continue;
    final head = lines.first.toUpperCase();
    if (head.startsWith('WEBVTT') ||
        head.startsWith('NOTE') ||
        head.startsWith('STYLE') ||
        head.startsWith('REGION')) {
      continue;
    }
    var timeLineIdx = -1;
    final limit = lines.length < 3 ? lines.length : 3;
    for (var i = 0; i < limit; i += 1) {
      if (_cueTimeRangeRegex.hasMatch(lines[i])) {
        timeLineIdx = i;
        break;
      }
    }
    if (timeLineIdx < 0 || timeLineIdx + 1 >= lines.length) continue;
    final timeMatch = _cueTimeRangeRegex.firstMatch(lines[timeLineIdx]);
    if (timeMatch == null) continue;
    final startSec = _parseSubtitleTimestampSeconds(timeMatch.group(1)!);
    final endSec = _parseSubtitleTimestampSeconds(timeMatch.group(2)!);
    if (startSec == null || endSec == null || endSec < startSec) continue;

    final payloadLine = lines[timeLineIdx + 1];
    final xywhMatch = _trickplayXywhRegex.firstMatch(payloadLine);
    if (xywhMatch == null) continue;
    final rawSheetPath = xywhMatch.group(1)!.trim();
    final x = int.tryParse(xywhMatch.group(2)!);
    final y = int.tryParse(xywhMatch.group(3)!);
    final width = int.tryParse(xywhMatch.group(4)!);
    final height = int.tryParse(xywhMatch.group(5)!);
    if (rawSheetPath.isEmpty ||
        x == null ||
        y == null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      continue;
    }

    var resolvedSheetUrl = rawSheetPath;
    if (baseUri != null) {
      try {
        resolvedSheetUrl = baseUri.resolve(rawSheetPath).toString();
      } catch (_) {
        resolvedSheetUrl = rawSheetPath;
      }
    }
    cues.add(
      TrickplayCue(
        startSeconds: startSec,
        endSeconds: endSec,
        sheetUrl: resolvedSheetUrl,
        x: x,
        y: y,
        width: width,
        height: height,
      ),
    );
  }

  cues.sort((a, b) => a.startSeconds.compareTo(b.startSeconds));
  return List<TrickplayCue>.unmodifiable(cues);
}

TrickplayCue? findTrickplayCueAt(
  List<TrickplayCue> cues,
  double positionSeconds,
) {
  if (cues.isEmpty || !positionSeconds.isFinite) return null;
  var low = 0;
  var high = cues.length - 1;
  var best = -1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (cues[mid].startSeconds <= positionSeconds) {
      best = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  if (best < 0) return null;
  final candidate = cues[best];
  return positionSeconds <= candidate.endSeconds ? candidate : null;
}

class PlaybackEntitlement {
  const PlaybackEntitlement({
    this.planCode = 'free',
    this.planName = 'Miễn phí',
    this.isPremium = false,
    this.hasRental = false,
    this.maxResolution = '720p',
    this.freeEpisodeLimit = 3,
    this.unlockedByCoins = false,
  });

  final String planCode;
  final String planName;
  final bool isPremium;
  final bool hasRental;
  final String maxResolution;
  final int freeEpisodeLimit;
  final bool unlockedByCoins;

  int get maxAllowedResolutionHeight =>
      PlaybackSession.parseResolutionHeight(maxResolution);

  factory PlaybackEntitlement.fromJson(
    Map<String, dynamic> json, {
    String fallbackMaxResolution = '720p',
  }) {
    return PlaybackEntitlement(
      planCode: json['planCode']?.toString() ?? 'free',
      planName: json['planName']?.toString() ?? 'Miễn phí',
      isPremium: (json['isPremium'] as bool?) ?? false,
      hasRental: (json['hasRental'] as bool?) ?? false,
      maxResolution: json['maxResolution']?.toString() ?? fallbackMaxResolution,
      freeEpisodeLimit: (json['freeEpisodeLimit'] as num?)?.toInt() ?? 3,
      unlockedByCoins: (json['unlockedByCoins'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'planCode': planCode,
        'planName': planName,
        'isPremium': isPremium,
        'hasRental': hasRental,
        'maxResolution': maxResolution,
        'freeEpisodeLimit': freeEpisodeLimit,
        'unlockedByCoins': unlockedByCoins,
      };
}

class PlaybackCapabilities {
  const PlaybackCapabilities({
    required this.supportsNativeControls,
    required this.supportsSubtitles,
    required this.supportsAiDubbing,
    required this.supportsDownload,
    required this.supportsWatchParty,
    required this.supportsProgressTracking,
  });

  final bool supportsNativeControls;
  final bool supportsSubtitles;
  final bool supportsAiDubbing;
  final bool supportsDownload;
  final bool supportsWatchParty;
  final bool supportsProgressTracking;

  factory PlaybackCapabilities.offlineLocal() {
    return const PlaybackCapabilities(
      supportsNativeControls: true,
      supportsSubtitles: true,
      supportsAiDubbing: true,
      supportsDownload: false,
      supportsWatchParty: false,
      supportsProgressTracking: true,
    );
  }

  factory PlaybackCapabilities.fallback({
    required bool isEmbed,
    required bool isWeb,
  }) {
    return PlaybackCapabilities(
      supportsNativeControls: !isEmbed,
      supportsSubtitles: !isEmbed,
      supportsAiDubbing: !isEmbed,
      supportsDownload: !isEmbed && !isWeb,
      supportsWatchParty: !isEmbed,
      supportsProgressTracking: !isEmbed,
    );
  }

  factory PlaybackCapabilities.fromJson(
    Map<String, dynamic>? json, {
    required bool isEmbed,
    required bool hasDownloadableSource,
    bool hasDrm = false,
    bool isWeb = false,
  }) {
    final defaultNative = !isEmbed;
    final defaultDownload = !isWeb && hasDownloadableSource && !hasDrm;
    if (json == null) {
      return PlaybackCapabilities(
        supportsNativeControls: defaultNative,
        supportsSubtitles: defaultNative,
        supportsAiDubbing: defaultNative,
        supportsDownload: defaultDownload,
        supportsWatchParty: defaultNative,
        supportsProgressTracking: defaultNative,
      );
    }
    return PlaybackCapabilities(
      supportsNativeControls:
          (json['supportsNativeControls'] as bool?) ?? defaultNative,
      supportsSubtitles: (json['supportsSubtitles'] as bool?) ?? defaultNative,
      supportsAiDubbing: (json['supportsAiDubbing'] as bool?) ?? defaultNative,
      supportsDownload: (json['supportsDownload'] as bool?) ?? defaultDownload,
      supportsWatchParty:
          (json['supportsWatchParty'] as bool?) ?? defaultNative,
      supportsProgressTracking:
          (json['supportsProgressTracking'] as bool?) ?? defaultNative,
    );
  }

  Map<String, dynamic> toJson() => {
        'supportsNativeControls': supportsNativeControls,
        'supportsSubtitles': supportsSubtitles,
        'supportsAiDubbing': supportsAiDubbing,
        'supportsDownload': supportsDownload,
        'supportsWatchParty': supportsWatchParty,
        'supportsProgressTracking': supportsProgressTracking,
      };
}

class PlaybackSession {
  PlaybackSession({
    required this.sessionId,
    required this.episodeId,
    required this.streamType,
    required this.manifestUrl,
    required this.directManifestUrl,
    required this.maxResolution,
    required this.resumePositionSeconds,
    required this.subtitles,
    required this.expiresAt,
    this.drm,
    this.activeSourceId,
    this.sources = const [],
    this.skipMarkers,
    this.trickplayUrl,
    this.entitlement = const PlaybackEntitlement(),
    PlaybackCapabilities? capabilities,
  }) : capabilities = capabilities ??
            PlaybackCapabilities.fromJson(
              null,
              isEmbed: streamType.toLowerCase() == 'embed',
              hasDownloadableSource: sources.isNotEmpty
                  ? sources.any((s) => !s.isEmbed)
                  : streamType.toLowerCase() != 'embed',
              hasDrm: drm != null,
              isWeb: PlatformInfo.isWeb,
            );

  final String sessionId;
  final String episodeId;
  final String streamType;
  final String manifestUrl;
  final String directManifestUrl;
  final String maxResolution;
  final int resumePositionSeconds;
  final DrmConfig? drm;
  final List<SubtitleTrack> subtitles;
  final DateTime expiresAt;
  final String? activeSourceId;
  final List<PlaybackSource> sources;
  final SkipMarkers? skipMarkers;
  final String? trickplayUrl;
  final PlaybackEntitlement entitlement;
  final PlaybackCapabilities capabilities;

  static int parseResolutionHeight(String resolution) {
    switch (resolution.trim().toLowerCase()) {
      case '480p':
        return 480;
      case '720p':
        return 720;
      case '1080p':
        return 1080;
      case '2160p':
      case '4k':
        return 2160;
      default:
        final match = RegExp(r'(\d{3,4})').firstMatch(resolution);
        return match != null ? (int.tryParse(match.group(1)!) ?? 720) : 720;
    }
  }

  int get maxAllowedResolutionHeight {
    final effective = entitlement.maxResolution.isNotEmpty
        ? entitlement.maxResolution
        : maxResolution;
    return parseResolutionHeight(effective);
  }

  factory PlaybackSession.fromJson(Map<String, dynamic> json) {
    final rawDrm = json['drm'] as Map<String, dynamic>?;
    final rawSubtitles = (json['subtitles'] as List<dynamic>?) ?? const [];
    final rawSources = (json['sources'] as List<dynamic>?) ?? const [];
    final rawSkipMarkers = json['skipMarkers'] as Map<String, dynamic>?;
    final rawTrickplayUrl = json['trickplayUrl']?.toString().trim();
    final trickplayUrl =
        (rawTrickplayUrl != null && rawTrickplayUrl.isNotEmpty)
            ? rawTrickplayUrl
            : null;
    final resolvedMaxResolution = json['maxResolution']?.toString() ?? '720p';
    final rawEntitlement = json['entitlement'];
    final parsedEntitlement = rawEntitlement is Map<String, dynamic>
        ? PlaybackEntitlement.fromJson(
            rawEntitlement,
            fallbackMaxResolution: resolvedMaxResolution,
          )
        : (rawEntitlement is Map
            ? PlaybackEntitlement.fromJson(
                Map<String, dynamic>.from(rawEntitlement),
                fallbackMaxResolution: resolvedMaxResolution,
              )
            : PlaybackEntitlement(maxResolution: resolvedMaxResolution));

    final parsedDrm = rawDrm != null ? DrmConfig.fromJson(rawDrm) : null;
    final parsedSources = rawSources
        .map((item) => PlaybackSource.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    final streamType = json['streamType'] as String;
    final activeSourceId = json['activeSourceId'] as String?;
    final activeSource = activeSourceId != null
        ? parsedSources.cast<PlaybackSource?>().firstWhere(
              (s) => s?.id == activeSourceId,
              orElse: () => null,
            )
        : (parsedSources.isNotEmpty ? parsedSources.first : null);
    final effectiveIsEmbed =
        activeSource?.isEmbed ?? (streamType.toLowerCase() == 'embed');
    final hasDownloadableSource = parsedSources.isNotEmpty
        ? parsedSources.any((s) => !s.isEmbed)
        : !effectiveIsEmbed;
    final rawCapabilities = json['capabilities'];
    final Map<String, dynamic>? capabilitiesMap =
        rawCapabilities is Map<String, dynamic>
            ? rawCapabilities
            : (rawCapabilities is Map
                ? Map<String, dynamic>.from(rawCapabilities)
                : null);
    final parsedCapabilities = PlaybackCapabilities.fromJson(
      capabilitiesMap,
      isEmbed: effectiveIsEmbed,
      hasDownloadableSource: hasDownloadableSource,
      hasDrm: parsedDrm != null,
      isWeb: PlatformInfo.isWeb,
    );

    return PlaybackSession(
      sessionId: json['sessionId'] as String,
      episodeId: json['episodeId'] as String,
      streamType: streamType,
      manifestUrl: json['manifestUrl'] as String,
      directManifestUrl: json['directManifestUrl'] as String,
      maxResolution: resolvedMaxResolution,
      resumePositionSeconds: (json['resumePositionSeconds'] as num).toInt(),
      drm: parsedDrm,
      subtitles: rawSubtitles
          .map((item) => SubtitleTrack.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      expiresAt: DateTime.parse(json['expiresAt'] as String),
      activeSourceId: activeSourceId,
      sources: parsedSources,
      skipMarkers:
          rawSkipMarkers != null ? SkipMarkers.fromJson(rawSkipMarkers) : null,
      trickplayUrl: trickplayUrl,
      entitlement: parsedEntitlement,
      capabilities: parsedCapabilities,
    );
  }

  PlaybackSession copyWith({
    String? manifestUrl,
    String? directManifestUrl,
    DrmConfig? drm,
    List<SubtitleTrack>? subtitles,
    DateTime? expiresAt,
    List<PlaybackSource>? sources,
    SkipMarkers? skipMarkers,
    bool clearSkipMarkers = false,
    String? trickplayUrl,
    bool clearTrickplayUrl = false,
  }) {
    return PlaybackSession(
      sessionId: sessionId,
      episodeId: episodeId,
      streamType: streamType,
      manifestUrl: manifestUrl ?? this.manifestUrl,
      directManifestUrl: directManifestUrl ?? this.directManifestUrl,
      maxResolution: maxResolution,
      resumePositionSeconds: resumePositionSeconds,
      drm: drm ?? this.drm,
      subtitles: subtitles ?? this.subtitles,
      expiresAt: expiresAt ?? this.expiresAt,
      activeSourceId: activeSourceId,
      sources: sources ?? this.sources,
      skipMarkers: clearSkipMarkers ? null : (skipMarkers ?? this.skipMarkers),
      trickplayUrl:
          clearTrickplayUrl ? null : (trickplayUrl ?? this.trickplayUrl),
      entitlement: entitlement,
      capabilities: capabilities,
    );
  }

  Map<String, dynamic> toJson() => {
        'sessionId': sessionId,
        'episodeId': episodeId,
        'streamType': streamType,
        'manifestUrl': manifestUrl,
        'directManifestUrl': directManifestUrl,
        'maxResolution': maxResolution,
        'resumePositionSeconds': resumePositionSeconds,
        'drm': drm?.toJson(),
        'subtitles': subtitles.map((s) => s.toJson()).toList(growable: false),
        'expiresAt': expiresAt.toIso8601String(),
        if (activeSourceId != null) 'activeSourceId': activeSourceId,
        if (sources.isNotEmpty)
          'sources': sources.map((s) => s.toJson()).toList(growable: false),
        if (skipMarkers != null) 'skipMarkers': skipMarkers!.toJson(),
        if (trickplayUrl != null && trickplayUrl!.isNotEmpty)
          'trickplayUrl': trickplayUrl,
        'entitlement': entitlement.toJson(),
        'capabilities': capabilities.toJson(),
      };
}

class ActivePlaybackSession {
  const ActivePlaybackSession({
    required this.sessionId,
    this.deviceId,
    required this.deviceName,
    required this.platform,
    this.episodeId,
    this.titleSlug = '',
    this.title = '',
    this.episodeTitle = '',
    this.startedAt,
    this.expiresAt,
  });

  final String sessionId;
  final String? deviceId;
  final String deviceName;
  final String platform;
  final String? episodeId;
  final String titleSlug;
  final String title;
  final String episodeTitle;
  final DateTime? startedAt;
  final DateTime? expiresAt;

  factory ActivePlaybackSession.fromJson(Map<String, dynamic> json) {
    DateTime? parseDate(Object? raw) {
      if (raw is String && raw.trim().isNotEmpty) {
        return DateTime.tryParse(raw.trim());
      }
      return null;
    }

    return ActivePlaybackSession(
      sessionId: json['sessionId']?.toString() ?? '',
      deviceId: json['deviceId']?.toString(),
      deviceName: json['deviceName']?.toString() ?? 'Thiết bị khác',
      platform: json['platform']?.toString() ?? '',
      episodeId: json['episodeId']?.toString(),
      titleSlug: json['titleSlug']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      episodeTitle: json['episodeTitle']?.toString() ?? '',
      startedAt: parseDate(json['startedAt']),
      expiresAt: parseDate(json['expiresAt']),
    );
  }
}

class RefreshedPlaybackTokens {
  const RefreshedPlaybackTokens({
    this.streamUrl,
    this.embedUrl,
    this.drmLicenseToken,
    this.expiresAt,
  });

  final String? streamUrl;
  final String? embedUrl;
  final String? drmLicenseToken;
  final DateTime? expiresAt;

  bool get isEmpty =>
      (streamUrl == null || streamUrl!.isEmpty) &&
      (embedUrl == null || embedUrl!.isEmpty) &&
      (drmLicenseToken == null || drmLicenseToken!.isEmpty);

  factory RefreshedPlaybackTokens.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(Object? raw) {
      final value = raw?.toString().trim();
      return (value != null && value.isNotEmpty) ? value : null;
    }

    final rawExpires = nonEmpty(json['expiresAt']);
    return RefreshedPlaybackTokens(
      streamUrl: nonEmpty(json['streamUrl']),
      embedUrl: nonEmpty(json['embedUrl']),
      drmLicenseToken: nonEmpty(json['drmLicenseToken']),
      expiresAt: rawExpires != null ? DateTime.tryParse(rawExpires) : null,
    );
  }
}

class CreatePlaybackSessionRequest {
  const CreatePlaybackSessionRequest({
    required this.episodeId,
    required this.deviceFingerprint,
    required this.platform,
    this.deviceName,
    this.sourceId,
    this.profileId,
    this.titleSlug,
    this.forceTakeover = false,
  });

  final String episodeId;
  final String deviceFingerprint;
  final String platform;
  final String? deviceName;
  final String? sourceId;
  final String? profileId;
  final String? titleSlug;
  final bool forceTakeover;

  Map<String, dynamic> toJson() => {
        'episodeId': episodeId,
        'deviceFingerprint': deviceFingerprint,
        'platform': platform,
        if (deviceName != null && deviceName!.isNotEmpty)
          'deviceName': deviceName,
        if (sourceId != null && sourceId!.isNotEmpty) 'sourceId': sourceId,
        if (profileId != null && profileId!.isNotEmpty) 'profileId': profileId,
        if (titleSlug != null && titleSlug!.trim().isNotEmpty)
          'titleSlug': titleSlug!.trim(),
        if (forceTakeover) 'forceTakeover': true,
      };
}

class PlaybackHeartbeatResponse {
  const PlaybackHeartbeatResponse({
    required this.ok,
    required this.expiresAt,
    this.refreshedTokens,
  });

  final bool ok;
  final DateTime expiresAt;
  final RefreshedPlaybackTokens? refreshedTokens;

  factory PlaybackHeartbeatResponse.fromJson(Map<String, dynamic> json) {
    final rawTokens = json['refreshedTokens'];
    final tokens = rawTokens is Map<String, dynamic>
        ? RefreshedPlaybackTokens.fromJson(rawTokens)
        : (rawTokens is Map
            ? RefreshedPlaybackTokens.fromJson(
                Map<String, dynamic>.from(rawTokens),
              )
            : null);
    return PlaybackHeartbeatResponse(
      ok: (json['ok'] as bool?) ?? false,
      expiresAt: DateTime.parse(json['expiresAt'] as String),
      refreshedTokens: (tokens != null && !tokens.isEmpty) ? tokens : null,
    );
  }
}

class DevicePlaybackState {
  const DevicePlaybackState({
    this.titleSlug,
    this.titleName,
    this.episodeId,
    this.episodeLabel,
    this.positionSeconds = 0.0,
    this.durationSeconds,
    this.isPlaying = false,
    this.volume,
    this.updatedAt,
  });

  final String? titleSlug;
  final String? titleName;
  final String? episodeId;
  final String? episodeLabel;
  final double positionSeconds;
  final double? durationSeconds;
  final bool isPlaying;
  final double? volume;
  final DateTime? updatedAt;

  static String? _cleanOpt(Object? raw) {
    final text = raw?.toString().trim();
    return (text != null && text.isNotEmpty) ? text : null;
  }

  static double? _parseOptDouble(Object? raw) {
    if (raw == null) return null;
    final parsed = raw is num
        ? raw.toDouble()
        : double.tryParse(raw.toString().trim());
    if (parsed == null || !parsed.isFinite) return null;
    return parsed;
  }

  factory DevicePlaybackState.fromJson(Map<String, dynamic> json) {
    final rawPos = _parseOptDouble(json['positionSeconds']) ?? 0.0;
    final rawDur = _parseOptDouble(json['durationSeconds']);
    final rawVol = _parseOptDouble(json['volume']);
    final rawUpdated = _cleanOpt(json['updatedAt']);
    return DevicePlaybackState(
      titleSlug: _cleanOpt(json['titleSlug']),
      titleName: _cleanOpt(json['titleName']),
      episodeId: _cleanOpt(json['episodeId']),
      episodeLabel: _cleanOpt(json['episodeLabel']),
      positionSeconds: rawPos >= 0 ? rawPos : 0.0,
      durationSeconds: rawDur != null && rawDur >= 0 ? rawDur : null,
      isPlaying: (json['isPlaying'] as bool?) ?? false,
      volume: rawVol?.clamp(0.0, 100.0).toDouble(),
      updatedAt: rawUpdated != null ? DateTime.tryParse(rawUpdated) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        if (titleSlug != null && titleSlug!.isNotEmpty) 'titleSlug': titleSlug,
        if (titleName != null && titleName!.isNotEmpty) 'titleName': titleName,
        if (episodeId != null && episodeId!.isNotEmpty) 'episodeId': episodeId,
        if (episodeLabel != null && episodeLabel!.isNotEmpty)
          'episodeLabel': episodeLabel,
        'positionSeconds': positionSeconds,
        if (durationSeconds != null) 'durationSeconds': durationSeconds,
        'isPlaying': isPlaying,
        if (volume != null) 'volume': volume,
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
      };

  DevicePlaybackState copyWith({
    String? titleSlug,
    String? titleName,
    String? episodeId,
    String? episodeLabel,
    double? positionSeconds,
    double? durationSeconds,
    bool? isPlaying,
    double? volume,
    DateTime? updatedAt,
  }) {
    return DevicePlaybackState(
      titleSlug: titleSlug ?? this.titleSlug,
      titleName: titleName ?? this.titleName,
      episodeId: episodeId ?? this.episodeId,
      episodeLabel: episodeLabel ?? this.episodeLabel,
      positionSeconds: positionSeconds ?? this.positionSeconds,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      isPlaying: isPlaying ?? this.isPlaying,
      volume: volume ?? this.volume,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DevicePlaybackState &&
        other.titleSlug == titleSlug &&
        other.titleName == titleName &&
        other.episodeId == episodeId &&
        other.episodeLabel == episodeLabel &&
        other.positionSeconds == positionSeconds &&
        other.durationSeconds == durationSeconds &&
        other.isPlaying == isPlaying &&
        other.volume == volume &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
        titleSlug,
        titleName,
        episodeId,
        episodeLabel,
        positionSeconds,
        durationSeconds,
        isPlaying,
        volume,
        updatedAt,
      );
}

class OnlineDevice {
  const OnlineDevice({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.isOnline,
    this.connectedAt,
    this.lastSeenAt,
    this.playbackState,
  });

  final String deviceId;
  final String deviceName;
  final String platform;
  final bool isOnline;
  final DateTime? connectedAt;
  final DateTime? lastSeenAt;
  final DevicePlaybackState? playbackState;

  factory OnlineDevice.fromJson(Map<String, dynamic> json) {
    DateTime? parseDate(Object? raw) {
      final text = raw?.toString().trim();
      if (text == null || text.isEmpty) return null;
      return DateTime.tryParse(text);
    }

    final rawPlaybackState = json['playbackState'];
    final playbackState = rawPlaybackState is Map<String, dynamic>
        ? DevicePlaybackState.fromJson(rawPlaybackState)
        : (rawPlaybackState is Map
            ? DevicePlaybackState.fromJson(
                Map<String, dynamic>.from(rawPlaybackState),
              )
            : null);

    final deviceId = json['deviceId']?.toString().trim() ?? '';
    final rawName = json['deviceName']?.toString().trim() ?? '';
    return OnlineDevice(
      deviceId: deviceId,
      deviceName: rawName.isNotEmpty ? rawName : deviceId,
      platform: json['platform']?.toString().trim() ?? 'web',
      isOnline: (json['isOnline'] as bool?) ?? false,
      connectedAt: parseDate(json['connectedAt']),
      lastSeenAt: parseDate(json['lastSeenAt']),
      playbackState: playbackState,
    );
  }

  OnlineDevice copyWith({
    String? deviceId,
    String? deviceName,
    String? platform,
    bool? isOnline,
    DateTime? connectedAt,
    DateTime? lastSeenAt,
    DevicePlaybackState? playbackState,
    bool clearPlaybackState = false,
  }) {
    return OnlineDevice(
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      platform: platform ?? this.platform,
      isOnline: isOnline ?? this.isOnline,
      connectedAt: connectedAt ?? this.connectedAt,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      playbackState:
          clearPlaybackState ? null : (playbackState ?? this.playbackState),
    );
  }

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'deviceName': deviceName,
        'platform': platform,
        'isOnline': isOnline,
        if (connectedAt != null) 'connectedAt': connectedAt!.toIso8601String(),
        if (lastSeenAt != null) 'lastSeenAt': lastSeenAt!.toIso8601String(),
        if (playbackState != null) 'playbackState': playbackState!.toJson(),
      };
}

class PlaybackHandoffEvent {
  const PlaybackHandoffEvent({
    required this.handoffId,
    required this.titleSlug,
    this.titleName,
    this.episodeId,
    this.episodeLabel,
    this.sourceId,
    this.positionSeconds = 0.0,
    this.durationSeconds,
    this.isPlaying = true,
    this.playbackSpeed = 1.0,
    this.subtitleLanguage,
    this.aiDubVoice,
    this.senderDeviceId,
    this.senderDeviceName,
  });

  final String handoffId;
  final String titleSlug;
  final String? titleName;
  final String? episodeId;
  final String? episodeLabel;
  final String? sourceId;
  final double positionSeconds;
  final double? durationSeconds;
  final bool isPlaying;
  final double playbackSpeed;
  final String? subtitleLanguage;
  final String? aiDubVoice;
  final String? senderDeviceId;
  final String? senderDeviceName;

  static String? _cleanOpt(Object? raw) {
    final text = raw?.toString().trim();
    return (text != null && text.isNotEmpty) ? text : null;
  }

  factory PlaybackHandoffEvent.fromJson(Map<String, dynamic> json) {
    final rawPosition = (json['positionSeconds'] as num?)?.toDouble() ?? 0.0;
    final rawDuration = (json['durationSeconds'] as num?)?.toDouble();
    final rawSpeed = (json['playbackSpeed'] as num?)?.toDouble() ?? 1.0;
    return PlaybackHandoffEvent(
      handoffId: json['handoffId']?.toString().trim() ?? '',
      titleSlug: json['titleSlug']?.toString().trim() ?? '',
      titleName: _cleanOpt(json['titleName']),
      episodeId: _cleanOpt(json['episodeId']),
      episodeLabel: _cleanOpt(json['episodeLabel']),
      sourceId: _cleanOpt(json['sourceId']),
      positionSeconds:
          rawPosition.isFinite && rawPosition >= 0 ? rawPosition : 0.0,
      durationSeconds: rawDuration != null &&
              rawDuration.isFinite &&
              rawDuration >= 0
          ? rawDuration
          : null,
      isPlaying: (json['isPlaying'] as bool?) ?? true,
      playbackSpeed:
          rawSpeed.isFinite ? rawSpeed.clamp(0.25, 4.0).toDouble() : 1.0,
      subtitleLanguage: _cleanOpt(json['subtitleLanguage']),
      aiDubVoice: _cleanOpt(json['aiDubVoice']),
      senderDeviceId: _cleanOpt(json['senderDeviceId']),
      senderDeviceName: _cleanOpt(json['senderDeviceName']),
    );
  }

  Map<String, dynamic> toJson() => {
        'handoffId': handoffId,
        'titleSlug': titleSlug,
        if (titleName != null) 'titleName': titleName,
        if (episodeId != null) 'episodeId': episodeId,
        if (episodeLabel != null) 'episodeLabel': episodeLabel,
        if (sourceId != null) 'sourceId': sourceId,
        'positionSeconds': positionSeconds,
        if (durationSeconds != null) 'durationSeconds': durationSeconds,
        'isPlaying': isPlaying,
        'playbackSpeed': playbackSpeed,
        if (subtitleLanguage != null) 'subtitleLanguage': subtitleLanguage,
        if (aiDubVoice != null) 'aiDubVoice': aiDubVoice,
        if (senderDeviceId != null) 'senderDeviceId': senderDeviceId,
        if (senderDeviceName != null) 'senderDeviceName': senderDeviceName,
      };
}

class RemoteControlCommand {
  const RemoteControlCommand({
    required this.command,
    this.value,
    this.commandId,
    this.senderDeviceId,
    this.senderDeviceName,
  });

  final String command;
  final num? value;
  final String? commandId;
  final String? senderDeviceId;
  final String? senderDeviceName;

  static String? _cleanOpt(Object? raw) {
    final text = raw?.toString().trim();
    return (text != null && text.isNotEmpty) ? text : null;
  }

  factory RemoteControlCommand.fromJson(Map<String, dynamic> json) {
    final rawValue = json['value'];
    final num? parsedValue = rawValue is num
        ? rawValue
        : (rawValue != null ? num.tryParse(rawValue.toString().trim()) : null);
    return RemoteControlCommand(
      command: json['command']?.toString().trim().toLowerCase() ?? '',
      value: parsedValue,
      commandId: _cleanOpt(json['commandId']),
      senderDeviceId: _cleanOpt(json['senderDeviceId']),
      senderDeviceName: _cleanOpt(json['senderDeviceName']),
    );
  }

  Map<String, dynamic> toJson() => {
        'command': command,
        if (value != null) 'value': value,
        if (commandId != null) 'commandId': commandId,
        if (senderDeviceId != null) 'senderDeviceId': senderDeviceId,
        if (senderDeviceName != null) 'senderDeviceName': senderDeviceName,
      };
}

class RemoteCommandAck {
  const RemoteCommandAck({
    required this.deviceId,
    required this.command,
    required this.ok,
    this.positionSeconds,
    this.isPlaying,
    this.volume,
    this.error,
    this.commandId,
    this.targetDeviceId,
    this.ackedAt,
  });

  final String deviceId;
  final String command;
  final bool ok;
  final double? positionSeconds;
  final bool? isPlaying;
  final double? volume;
  final String? error;
  final String? commandId;
  final String? targetDeviceId;
  final DateTime? ackedAt;

  static String? _cleanOpt(Object? raw) {
    final text = raw?.toString().trim();
    return (text != null && text.isNotEmpty) ? text : null;
  }

  static double? _parseOptDouble(Object? raw) {
    if (raw == null) return null;
    final parsed = raw is num
        ? raw.toDouble()
        : double.tryParse(raw.toString().trim());
    if (parsed == null || !parsed.isFinite) return null;
    return parsed;
  }

  factory RemoteCommandAck.fromJson(Map<String, dynamic> json) {
    final rawPos = _parseOptDouble(json['positionSeconds']);
    final rawVol = _parseOptDouble(json['volume']);
    final rawAckedAt = _cleanOpt(json['ackedAt']);
    return RemoteCommandAck(
      deviceId: json['deviceId']?.toString().trim() ?? '',
      command: json['command']?.toString().trim().toLowerCase() ?? '',
      ok: (json['ok'] as bool?) ?? false,
      positionSeconds: rawPos != null && rawPos >= 0 ? rawPos : null,
      isPlaying: json['isPlaying'] is bool ? json['isPlaying'] as bool : null,
      volume: rawVol?.clamp(0.0, 100.0).toDouble(),
      error: _cleanOpt(json['error']),
      commandId: _cleanOpt(json['commandId']),
      targetDeviceId: _cleanOpt(json['targetDeviceId']),
      ackedAt: rawAckedAt != null ? DateTime.tryParse(rawAckedAt) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'command': command,
        'ok': ok,
        if (positionSeconds != null) 'positionSeconds': positionSeconds,
        if (isPlaying != null) 'isPlaying': isPlaying,
        if (volume != null) 'volume': volume,
        if (error != null) 'error': error,
        if (commandId != null) 'commandId': commandId,
        if (targetDeviceId != null) 'targetDeviceId': targetDeviceId,
        if (ackedAt != null) 'ackedAt': ackedAt!.toIso8601String(),
      };
}

class TimestampMoment {
  const TimestampMoment({
    required this.id,
    required this.episodeId,
    required this.titleSlug,
    required this.titleName,
    this.episodeLabel,
    required this.positionSeconds,
    this.note,
    this.thumbnailPath,
    required this.createdAt,
  });

  final String id;
  final String episodeId;
  final String titleSlug;
  final String titleName;
  final String? episodeLabel;
  final int positionSeconds;
  final String? note;
  final String? thumbnailPath;
  final DateTime createdAt;

  static String? _cleanOpt(Object? raw) {
    final text = raw?.toString().trim();
    return (text != null && text.isNotEmpty) ? text : null;
  }

  static int _parseNonNegInt(Object? raw) {
    final parsed = raw is num
        ? raw.toInt()
        : int.tryParse(raw?.toString().trim() ?? '');
    if (parsed == null || parsed < 0) return 0;
    return parsed;
  }

  factory TimestampMoment.fromMap(Map<String, dynamic> map) {
    final rawCreated = (map['created_at'] ?? map['createdAt'])?.toString();
    final createdAt = DateTime.tryParse(rawCreated ?? '')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return TimestampMoment(
      id: (map['id']?.toString() ?? '').trim(),
      episodeId:
          ((map['episode_id'] ?? map['episodeId'])?.toString() ?? '').trim(),
      titleSlug:
          ((map['title_slug'] ?? map['titleSlug'])?.toString() ?? '').trim(),
      titleName:
          ((map['title_name'] ?? map['titleName'])?.toString() ?? '').trim(),
      episodeLabel: _cleanOpt(map['episode_title'] ?? map['episodeLabel']),
      positionSeconds:
          _parseNonNegInt(map['position_seconds'] ?? map['positionSeconds']),
      note: _cleanOpt(map['note']),
      thumbnailPath:
          _cleanOpt(map['thumbnail_path'] ?? map['thumbnailPath']),
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'episode_id': episodeId,
        'title_slug': titleSlug,
        'title_name': titleName,
        'episode_title': episodeLabel,
        'position_seconds': positionSeconds < 0 ? 0 : positionSeconds,
        'note': note,
        'thumbnail_path': thumbnailPath,
        'created_at': createdAt.toUtc().toIso8601String(),
      };

  factory TimestampMoment.fromJson(Map<String, dynamic> json) =>
      TimestampMoment.fromMap(json);

  Map<String, dynamic> toJson() => {
        'id': id,
        'episodeId': episodeId,
        'titleSlug': titleSlug,
        'titleName': titleName,
        if (episodeLabel != null) 'episodeLabel': episodeLabel,
        'positionSeconds': positionSeconds < 0 ? 0 : positionSeconds,
        if (note != null) 'note': note,
        if (thumbnailPath != null) 'thumbnailPath': thumbnailPath,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  TimestampMoment copyWith({
    String? id,
    String? episodeId,
    String? titleSlug,
    String? titleName,
    String? episodeLabel,
    int? positionSeconds,
    String? note,
    String? thumbnailPath,
    DateTime? createdAt,
  }) {
    return TimestampMoment(
      id: id ?? this.id,
      episodeId: episodeId ?? this.episodeId,
      titleSlug: titleSlug ?? this.titleSlug,
      titleName: titleName ?? this.titleName,
      episodeLabel: episodeLabel ?? this.episodeLabel,
      positionSeconds: positionSeconds ?? this.positionSeconds,
      note: note ?? this.note,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TimestampMoment &&
        other.id == id &&
        other.episodeId == episodeId &&
        other.titleSlug == titleSlug &&
        other.titleName == titleName &&
        other.episodeLabel == episodeLabel &&
        other.positionSeconds == positionSeconds &&
        other.note == note &&
        other.thumbnailPath == thumbnailPath &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        episodeId,
        titleSlug,
        titleName,
        episodeLabel,
        positionSeconds,
        note,
        thumbnailPath,
        createdAt,
      );
}

class ShortWatchHistoryEntry {
  const ShortWatchHistoryEntry({
    required this.shortId,
    required this.title,
    this.posterUrl,
    required this.watchedAt,
    this.positionSeconds = 0,
    this.durationSeconds = 0,
  });

  final String shortId;
  final String title;
  final String? posterUrl;
  final DateTime watchedAt;
  final int positionSeconds;
  final int durationSeconds;

  static String? _cleanOpt(Object? raw) {
    final text = raw?.toString().trim();
    return (text != null && text.isNotEmpty) ? text : null;
  }

  static int _parseNonNegInt(Object? raw) {
    final parsed = raw is num
        ? raw.toInt()
        : int.tryParse(raw?.toString().trim() ?? '');
    if (parsed == null || parsed < 0) return 0;
    return parsed;
  }

  factory ShortWatchHistoryEntry.fromMap(Map<String, dynamic> map) {
    final rawWatched = (map['watched_at'] ?? map['watchedAt'])?.toString();
    final watchedAt = DateTime.tryParse(rawWatched ?? '')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return ShortWatchHistoryEntry(
      shortId: ((map['short_id'] ?? map['shortId'])?.toString() ?? '').trim(),
      title: (map['title']?.toString() ?? '').trim(),
      posterUrl: _cleanOpt(map['poster_url'] ?? map['posterUrl']),
      watchedAt: watchedAt,
      positionSeconds:
          _parseNonNegInt(map['position_seconds'] ?? map['positionSeconds']),
      durationSeconds:
          _parseNonNegInt(map['duration_seconds'] ?? map['durationSeconds']),
    );
  }

  Map<String, dynamic> toMap() => {
        'short_id': shortId,
        'title': title,
        'poster_url': posterUrl,
        'position_seconds': positionSeconds < 0 ? 0 : positionSeconds,
        'duration_seconds': durationSeconds < 0 ? 0 : durationSeconds,
        'watched_at': watchedAt.toUtc().toIso8601String(),
      };

  factory ShortWatchHistoryEntry.fromJson(Map<String, dynamic> json) =>
      ShortWatchHistoryEntry.fromMap(json);

  Map<String, dynamic> toJson() => {
        'shortId': shortId,
        'title': title,
        if (posterUrl != null) 'posterUrl': posterUrl,
        'positionSeconds': positionSeconds < 0 ? 0 : positionSeconds,
        'durationSeconds': durationSeconds < 0 ? 0 : durationSeconds,
        'watchedAt': watchedAt.toUtc().toIso8601String(),
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ShortWatchHistoryEntry &&
        other.shortId == shortId &&
        other.title == title &&
        other.posterUrl == posterUrl &&
        other.watchedAt == watchedAt &&
        other.positionSeconds == positionSeconds &&
        other.durationSeconds == durationSeconds;
  }

  @override
  int get hashCode => Object.hash(
        shortId,
        title,
        posterUrl,
        watchedAt,
        positionSeconds,
        durationSeconds,
      );
}

class SubtitleAutoSyncResult {
  const SubtitleAutoSyncResult({
    required this.shiftSeconds,
    required this.confidence,
    required this.matchedOnsets,
    required this.method,
  });

  final double shiftSeconds;
  final double confidence;
  final int matchedOnsets;
  final String method;

  factory SubtitleAutoSyncResult.fromJson(Map<String, dynamic> json) {
    final rawShift = json['shiftSeconds'];
    final parsedShift = rawShift is num
        ? rawShift.toDouble()
        : double.tryParse(rawShift?.toString().trim() ?? '') ?? 0.0;
    final rawConf = json['confidence'];
    final parsedConf = rawConf is num
        ? rawConf.toDouble()
        : double.tryParse(rawConf?.toString().trim() ?? '') ?? 0.0;
    final rawMatched = json['matchedOnsets'];
    final parsedMatched = rawMatched is num
        ? rawMatched.toInt()
        : int.tryParse(rawMatched?.toString().trim() ?? '') ?? 0;
    return SubtitleAutoSyncResult(
      shiftSeconds: parsedShift.isFinite ? parsedShift : 0.0,
      confidence:
          parsedConf.isFinite ? parsedConf.clamp(0.0, 1.0).toDouble() : 0.0,
      matchedOnsets: parsedMatched < 0 ? 0 : parsedMatched,
      method: json['method']?.toString().trim() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'shiftSeconds': shiftSeconds,
        'confidence': confidence,
        'matchedOnsets': matchedOnsets,
        'method': method,
      };
}
