import '../domain/models/offline_vault_models.dart';

export '../domain/models/offline_vault_models.dart';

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
    int? maxHeight,
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    throw UnsupportedError(
      'Tải ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.',
    );
  }

  Future<String> downloadAndEncryptMp4({
    required String episodeId,
    required String mediaUrl,
    Map<String, String> headers = const {},
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    Future<void> Function()? waitIfPaused,
  }) async {
    throw UnsupportedError(
      'Tải ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.',
    );
  }

  Future<VaultProxySession> startProxy({
    required String episodeId,
    required DateTime licenseExpiresAt,
    String? manifestPathOverride,
  }) async {
    throw UnsupportedError(
      'Phát ngoại tuyến chỉ khả dụng trên ứng dụng Windows và Android.',
    );
  }

  Future<String?> downloadOfflineSubtitle({
    required String episodeId,
    required String subtitleUrl,
    Map<String, String> headers = const {},
    String? language,
    bool Function()? isCancelled,
  }) async =>
      null;

  Future<void> deleteLocalFile(String? filePath) async {}

  Future<void> deleteEpisodeVault(String episodeId) async {}

  Future<void> deleteVaultDirectory(String localManifestPath) async {}

  Future<int> calculateTotalVaultSizeBytes() async => 0;

  Future<int> calculateEpisodeSizeBytes(String episodeId) async => 0;

  Future<int> pruneOrphanVaultDirectories(Set<String> validEpisodeIds) async =>
      0;

  void dispose() {}
}
