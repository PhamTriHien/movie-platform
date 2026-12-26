String inferOfflineStreamType({
  String? streamType,
  String? urlOrPath,
}) {
  final explicit = streamType?.trim().toLowerCase();
  if (explicit == 'dash' || explicit == 'mp4' || explicit == 'hls') {
    return explicit!;
  }
  final raw = (urlOrPath ?? '').trim().toLowerCase();
  if (raw.isEmpty) return 'hls';
  final path = Uri.tryParse(raw)?.path ?? raw;
  if (path.endsWith('.mpd') || raw.contains('.mpd')) return 'dash';
  if (path.endsWith('.mp4') || raw.contains('.mp4')) return 'mp4';
  return 'hls';
}

enum OfflineDrmMode {
  widevineOffline('widevine_offline'),
  desktopAes256('desktop_aes256');

  const OfflineDrmMode(this.value);
  final String value;

  static OfflineDrmMode fromString(String value) {
    return OfflineDrmMode.values.firstWhere(
      (mode) => mode.value == value,
      orElse: () => OfflineDrmMode.desktopAes256,
    );
  }
}

enum OfflineDownloadStatus {
  downloading('downloading'),
  active('active'),
  failed('failed'),
  revoked('revoked'),
  expired('expired');

  const OfflineDownloadStatus(this.value);
  final String value;

  static OfflineDownloadStatus fromString(String value) {
    final normalized = value.trim().toLowerCase();
    return OfflineDownloadStatus.values.firstWhere(
      (status) => status.value == normalized,
      orElse: () => OfflineDownloadStatus.active,
    );
  }
}

class OfflineDownloadItem {
  const OfflineDownloadItem({
    required this.id,
    required this.episodeId,
    required this.deviceId,
    required this.drmMode,
    required this.licenseExpiresAt,
    required this.status,
    required this.createdAt,
    this.streamType = 'hls',
    this.manifestUrl,
    this.drmLicenseUrl,
    this.drmToken,
  });

  final String id;
  final String episodeId;
  final String deviceId;
  final OfflineDrmMode drmMode;
  final DateTime licenseExpiresAt;
  final OfflineDownloadStatus status;
  final String streamType;
  final String? manifestUrl;
  final String? drmLicenseUrl;
  final String? drmToken;
  final DateTime createdAt;

  factory OfflineDownloadItem.fromJson(Map<String, dynamic> json) {
    final manifestUrl = json['manifestUrl'] as String?;
    return OfflineDownloadItem(
      id: json['id'] as String,
      episodeId: json['episodeId'] as String,
      deviceId: json['deviceId'] as String,
      drmMode: OfflineDrmMode.fromString(json['drmMode'] as String),
      licenseExpiresAt: DateTime.parse(json['licenseExpiresAt'] as String),
      status: OfflineDownloadStatus.fromString(json['status'] as String),
      streamType: inferOfflineStreamType(
        streamType: json['streamType'] as String?,
        urlOrPath: manifestUrl,
      ),
      manifestUrl: manifestUrl,
      drmLicenseUrl: json['drmLicenseUrl'] as String?,
      drmToken: json['drmToken'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'episodeId': episodeId,
        'deviceId': deviceId,
        'drmMode': drmMode.value,
        'licenseExpiresAt': licenseExpiresAt.toIso8601String(),
        'status': status.value,
        'streamType': streamType,
        'manifestUrl': manifestUrl,
        'drmLicenseUrl': drmLicenseUrl,
        'drmToken': drmToken,
        'createdAt': createdAt.toIso8601String(),
      };
}

class LocalOfflineRecord {
  const LocalOfflineRecord({
    required this.id,
    required this.episodeId,
    required this.titleSlug,
    required this.titleName,
    required this.episodeTitle,
    required this.localManifestPath,
    required this.drmMode,
    required this.licenseExpiresAt,
    required this.status,
    required this.progressPercent,
    required this.createdAt,
    this.streamType = 'hls',
    this.posterUrl,
    this.drmLicenseUrl,
    this.drmToken,
    this.offlineKeySetId,
    this.localSubtitlePath,
    this.subtitleLanguage,
    this.subtitleLabel,
  });

  final String id;
  final String episodeId;
  final String titleSlug;
  final String titleName;
  final String episodeTitle;
  final String? posterUrl;
  final String localManifestPath;
  final OfflineDrmMode drmMode;
  final DateTime licenseExpiresAt;
  final OfflineDownloadStatus status;
  final int progressPercent;
  final String streamType;
  final String? drmLicenseUrl;
  final String? drmToken;
  final String? offlineKeySetId;
  final String? localSubtitlePath;
  final String? subtitleLanguage;
  final String? subtitleLabel;
  final DateTime createdAt;

  bool get isExpired =>
      !DateTime.now().toUtc().isBefore(licenseExpiresAt.toUtc());

  bool get isPlayable =>
      status == OfflineDownloadStatus.active &&
      progressPercent >= 100 &&
      !isExpired;

  LocalOfflineRecord copyWith({
    String? localManifestPath,
    OfflineDownloadStatus? status,
    int? progressPercent,
    DateTime? licenseExpiresAt,
    String? streamType,
    String? offlineKeySetId,
    String? localSubtitlePath,
    String? subtitleLanguage,
    String? subtitleLabel,
  }) {
    return LocalOfflineRecord(
      id: id,
      episodeId: episodeId,
      titleSlug: titleSlug,
      titleName: titleName,
      episodeTitle: episodeTitle,
      posterUrl: posterUrl,
      localManifestPath: localManifestPath ?? this.localManifestPath,
      drmMode: drmMode,
      licenseExpiresAt: licenseExpiresAt ?? this.licenseExpiresAt,
      status: status ?? this.status,
      progressPercent: progressPercent ?? this.progressPercent,
      streamType: streamType ?? this.streamType,
      drmLicenseUrl: drmLicenseUrl,
      drmToken: drmToken,
      offlineKeySetId: offlineKeySetId ?? this.offlineKeySetId,
      localSubtitlePath: localSubtitlePath ?? this.localSubtitlePath,
      subtitleLanguage: subtitleLanguage ?? this.subtitleLanguage,
      subtitleLabel: subtitleLabel ?? this.subtitleLabel,
      createdAt: createdAt,
    );
  }

  factory LocalOfflineRecord.fromDbMap(Map<String, Object?> map) {
    final localManifestPath = map['local_manifest_path'] as String;
    return LocalOfflineRecord(
      id: map['id'] as String,
      episodeId: map['episode_id'] as String,
      titleSlug: map['title_slug'] as String,
      titleName: map['title_name'] as String,
      episodeTitle: map['episode_title'] as String,
      posterUrl: map['poster_url'] as String?,
      localManifestPath: localManifestPath,
      drmMode: OfflineDrmMode.fromString(map['drm_mode'] as String),
      licenseExpiresAt: DateTime.parse(map['license_expires_at'] as String),
      status: OfflineDownloadStatus.fromString(map['status'] as String),
      progressPercent: (map['progress_percent'] as num?)?.toInt() ?? 0,
      streamType: inferOfflineStreamType(
        streamType: map['stream_type'] as String?,
        urlOrPath: localManifestPath,
      ),
      drmLicenseUrl: map['drm_license_url'] as String?,
      drmToken: map['drm_token'] as String?,
      offlineKeySetId: map['offline_key_set_id'] as String?,
      localSubtitlePath: map['local_subtitle_path'] as String?,
      subtitleLanguage: map['subtitle_language'] as String?,
      subtitleLabel: map['subtitle_label'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String),
    );
  }

  Map<String, Object?> toDbMap() => {
        'id': id,
        'episode_id': episodeId,
        'title_slug': titleSlug,
        'title_name': titleName,
        'episode_title': episodeTitle,
        'poster_url': posterUrl,
        'local_manifest_path': localManifestPath,
        'drm_mode': drmMode.value,
        'license_expires_at': licenseExpiresAt.toIso8601String(),
        'status': status.value,
        'progress_percent': progressPercent,
        'stream_type': streamType,
        'drm_license_url': drmLicenseUrl,
        'drm_token': drmToken,
        'offline_key_set_id': offlineKeySetId,
        'local_subtitle_path': localSubtitlePath,
        'subtitle_language': subtitleLanguage,
        'subtitle_label': subtitleLabel,
        'created_at': createdAt.toIso8601String(),
      };
}

class ActiveDownloadTask {
  const ActiveDownloadTask({
    required this.episodeId,
    required this.titleSlug,
    required this.titleName,
    required this.episodeTitle,
    this.posterUrl,
    this.progress = 0.0,
    this.isCancelling = false,
    this.isPaused = false,
  });

  final String episodeId;
  final String titleSlug;
  final String titleName;
  final String episodeTitle;
  final String? posterUrl;
  final double progress;
  final bool isCancelling;
  final bool isPaused;

  ActiveDownloadTask copyWith({
    double? progress,
    bool? isCancelling,
    bool? isPaused,
  }) {
    return ActiveDownloadTask(
      episodeId: episodeId,
      titleSlug: titleSlug,
      titleName: titleName,
      episodeTitle: episodeTitle,
      posterUrl: posterUrl,
      progress: progress ?? this.progress,
      isCancelling: isCancelling ?? this.isCancelling,
      isPaused: isPaused ?? this.isPaused,
    );
  }
}
