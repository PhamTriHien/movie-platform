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
    this.server,
    this._onClose,
  });

  final String playlistUrl;
  final String token;
  final dynamic server;
  final Future<void> Function()? _onClose;

  Future<void> close() async => _onClose?.call();
}
