import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.hasUpdate,
    required this.releaseUrl,
    this.releaseName,
    this.releaseNotes,
    this.publishedAt,
  });

  final String currentVersion;
  final String latestVersion;
  final bool hasUpdate;
  final String releaseUrl;
  final String? releaseName;
  final String? releaseNotes;
  final DateTime? publishedAt;
}

class AppUpdateService {
  AppUpdateService({
    http.Client? httpClient,
    this._currentVersionProvider,
    this._fallbackVersion = defaultFallbackVersion,
    Uri? latestReleaseUri,
    this._timeout = const Duration(seconds: 10),
  })  : _httpClient = httpClient,
        _ownsClient = httpClient == null,
        _latestReleaseUri = latestReleaseUri ?? defaultLatestReleaseUri;

  static const String defaultFallbackVersion = '1.0.26';
  static const String defaultReleasesPageUrl =
      'https://github.com/PhamTriHien/movie-platform/releases/latest';
  static final Uri defaultLatestReleaseUri = Uri.parse(
    'https://api.github.com/repos/PhamTriHien/movie-platform/releases/latest',
  );

  static AppUpdateService? _shared;
  static AppUpdateService get shared => _shared ??= AppUpdateService();
  static void registerShared(AppUpdateService service) {
    _shared = service;
  }

  static void clearShared(AppUpdateService service) {
    if (identical(_shared, service)) {
      _shared = null;
    }
  }

  http.Client? _httpClient;
  final bool _ownsClient;
  final Future<String> Function()? _currentVersionProvider;
  final String _fallbackVersion;
  final Uri _latestReleaseUri;
  final Duration _timeout;
  String? _cachedVersion;

  static String normalizeVersion(String raw) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
      cleaned = cleaned.substring(1).trim();
    }
    final plusIndex = cleaned.indexOf('+');
    if (plusIndex >= 0) {
      cleaned = cleaned.substring(0, plusIndex).trim();
    }
    return cleaned;
  }

  static int compareSemver(String a, String b) {
    final normA = normalizeVersion(a);
    final normB = normalizeVersion(b);

    final partsA = _splitSemver(normA);
    final partsB = _splitSemver(normB);

    for (var i = 0; i < 3; i++) {
      final diff = partsA.core[i].compareTo(partsB.core[i]);
      if (diff != 0) return diff;
    }

    final preA = partsA.prerelease;
    final preB = partsB.prerelease;
    if (preA == null && preB == null) return 0;
    if (preA == null) return 1;
    if (preB == null) return -1;

    final idA = preA.split('.');
    final idB = preB.split('.');
    final maxLen = idA.length > idB.length ? idA.length : idB.length;
    for (var i = 0; i < maxLen; i++) {
      if (i >= idA.length) return -1;
      if (i >= idB.length) return 1;
      final numA = int.tryParse(idA[i]);
      final numB = int.tryParse(idB[i]);
      if (numA != null && numB != null) {
        final diff = numA.compareTo(numB);
        if (diff != 0) return diff;
      } else if (numA != null) {
        return -1;
      } else if (numB != null) {
        return 1;
      } else {
        final diff = idA[i].compareTo(idB[i]);
        if (diff != 0) return diff;
      }
    }
    return 0;
  }

  static ({List<int> core, String? prerelease}) _splitSemver(String version) {
    final dashIndex = version.indexOf('-');
    final coreText = dashIndex >= 0 ? version.substring(0, dashIndex) : version;
    final prerelease = dashIndex >= 0 && dashIndex + 1 < version.length
        ? version.substring(dashIndex + 1).trim()
        : null;
    final rawSegments = coreText.split('.');
    final core = <int>[
      rawSegments.isNotEmpty ? (int.tryParse(rawSegments[0].trim()) ?? 0) : 0,
      rawSegments.length > 1 ? (int.tryParse(rawSegments[1].trim()) ?? 0) : 0,
      rawSegments.length > 2 ? (int.tryParse(rawSegments[2].trim()) ?? 0) : 0,
    ];
    return (
      core: core,
      prerelease: (prerelease != null && prerelease.isNotEmpty)
          ? prerelease
          : null,
    );
  }

  Future<String> getCurrentVersion() async {
    if (_cachedVersion != null && _cachedVersion!.isNotEmpty) {
      return _cachedVersion!;
    }
    if (_currentVersionProvider != null) {
      try {
        final provided = normalizeVersion(await _currentVersionProvider());
        if (provided.isNotEmpty) {
          _cachedVersion = provided;
          return provided;
        }
      } catch (_) {}
    } else {
      try {
        final info = await PackageInfo.fromPlatform();
        final version = normalizeVersion(info.version);
        if (version.isNotEmpty) {
          _cachedVersion = version;
          return version;
        }
      } on MissingPluginException {
        // Fallback for tests or headless runtimes without platform plugin.
      } on PlatformException {
        // Fallback if platform package metadata cannot be queried.
      } catch (_) {}
    }
    _cachedVersion = normalizeVersion(_fallbackVersion);
    return _cachedVersion!;
  }

  Future<AppUpdateInfo> checkForUpdate() async {
    final currentVersion = await getCurrentVersion();
    final client = _httpClient ??= http.Client();

    late http.Response response;
    try {
      response = await client.get(
        _latestReleaseUri,
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'MoviePlatformApp/$currentVersion',
        },
      ).timeout(_timeout);
    } on TimeoutException {
      throw const FormatException(
        'Quá thời gian kiểm tra cập nhật. Vui lòng thử lại.',
      );
    } catch (_) {
      throw const FormatException(
        'Không thể kết nối để kiểm tra cập nhật. Vui lòng thử lại sau.',
      );
    }

    if (response.statusCode == 404) {
      return AppUpdateInfo(
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        hasUpdate: false,
        releaseUrl: defaultReleasesPageUrl,
      );
    }
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw const FormatException(
        'Hệ thống đang tạm giới hạn lượt kiểm tra. Vui lòng thử lại sau.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const FormatException(
        'Không thể kiểm tra phiên bản mới lúc này. Vui lòng thử lại sau.',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw const FormatException(
        'Dữ liệu phiên bản mới không hợp lệ.',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        'Dữ liệu phiên bản mới không hợp lệ.',
      );
    }

    final rawTag = (decoded['tag_name'] ?? decoded['name'] ?? '').toString();
    final latestVersion = normalizeVersion(rawTag);
    if (latestVersion.isEmpty) {
      throw const FormatException(
        'Không đọc được thông tin phiên bản mới.',
      );
    }

    final rawUrl = (decoded['html_url'] ?? '').toString().trim();
    final releaseUrl = rawUrl.isNotEmpty ? rawUrl : defaultReleasesPageUrl;
    final rawName = decoded['name']?.toString().trim();
    final rawNotes = decoded['body']?.toString().trim();
    final publishedAt = DateTime.tryParse(
      decoded['published_at']?.toString() ?? '',
    )?.toUtc();

    final hasUpdate = compareSemver(latestVersion, currentVersion) > 0;
    return AppUpdateInfo(
      currentVersion: currentVersion,
      latestVersion: latestVersion,
      hasUpdate: hasUpdate,
      releaseUrl: releaseUrl,
      releaseName: (rawName != null && rawName.isNotEmpty) ? rawName : null,
      releaseNotes: (rawNotes != null && rawNotes.isNotEmpty) ? rawNotes : null,
      publishedAt: publishedAt,
    );
  }

  void dispose() {
    clearShared(this);
    if (_ownsClient) {
      _httpClient?.close();
    }
    _httpClient = null;
  }
}
