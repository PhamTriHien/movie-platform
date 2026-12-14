class VaultCryptoException implements Exception {
  const VaultCryptoException(this.message);
  final String message;

  @override
  String toString() => 'VaultCryptoException: $message';
}

class VaultLicenseExpiredException implements Exception {
  const VaultLicenseExpiredException(this.message);
  final String message;

  @override
  String toString() => 'VaultLicenseExpiredException: $message';
}

class DownloadCancelledException implements Exception {
  const DownloadCancelledException([this.message = 'Đã hủy tải xuống.']);
  final String message;

  @override
  String toString() => 'DownloadCancelledException: $message';
}

class VaultProxySession {
  const VaultProxySession({
    required this.playlistUrl,
    required this.token,
  });

  final String playlistUrl;
  final String token;

  Future<void> close() async {}
}

class DesktopOfflineVault {
  DesktopOfflineVault({
    Object? secureStorage,
    Object? secretKey,
    Object? httpClient,
    Object? vaultRootProvider,
  });

  Future<String> downloadAndEncryptHls({
    required String episodeId,
    required String manifestUrl,
    Map<String, String> headers = const {},
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    throw UnsupportedError('Tải ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.');
  }

  Future<String> downloadAndEncryptMp4({
    required String episodeId,
    required String mediaUrl,
    Map<String, String> headers = const {},
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    throw UnsupportedError('Tải ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.');
  }

  Future<VaultProxySession> startProxy({
    required String episodeId,
    required DateTime licenseExpiresAt,
    String? manifestPathOverride,
  }) async {
    throw UnsupportedError('Phát ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.');
  }

  Future<void> deleteEpisodeVault(String episodeId) async {}

  Future<int> calculateTotalVaultSizeBytes() async => 0;

  Future<int> calculateEpisodeSizeBytes(String episodeId) async => 0;
}
