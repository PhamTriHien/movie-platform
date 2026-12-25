import 'dart:async';

import '../../domain/models/api_error.dart';

const String _defaultErrorFallback = 'Đã xảy ra lỗi. Vui lòng thử lại.';
const String _networkErrorMessage =
    'Không thể kết nối đến máy chủ. Vui lòng kiểm tra mạng và thử lại.';
const String _timeoutErrorMessage =
    'Yêu cầu quá thời gian chờ. Vui lòng thử lại.';
const String _rateLimitMessage =
    'Bạn thao tác quá nhanh. Vui lòng đợi ít giây rồi thử lại.';
const String _playbackErrorMessage =
    'Không thể phát video lúc này. Vui lòng đổi nguồn phát hoặc thử lại.';

final RegExp _technicalPrefixPattern = RegExp(
  r'^(?:DomainApiException|ApiException|HttpException|SocketException|ClientException|TimeoutException|FormatException|StateError|Exception|Error)(?:\([^)]*\))?\s*:\s*',
  caseSensitive: false,
);
final RegExp _vietnameseDiacriticPattern = RegExp(
  r'[àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ]',
  caseSensitive: false,
);
final RegExp _technicalNoisePattern = RegExp(
  r'(libmpv|exoplayer|media_err|\bhls\b|socketexception|clientexception|handshakeexception|stack\s*trace|errno|xmlhttprequest|null check operator|nosuchmethoderror|rangeerror|assertion failed|bad state|https?://)',
  caseSensitive: false,
);

String _stripTechnicalPrefixes(String raw) {
  var value = raw.trim();
  while (true) {
    final next = value.replaceFirst(_technicalPrefixPattern, '').trim();
    if (next == value) break;
    value = next;
  }
  final firstLine = value.split('\n').first.trim();
  return firstLine;
}

bool _isFriendlyVietnamese(String text) {
  if (text.isEmpty || text.length > 240) return false;
  if (_technicalNoisePattern.hasMatch(text)) return false;
  return _vietnameseDiacriticPattern.hasMatch(text);
}

String? _formatApiCode(String? code) {
  switch (code?.trim().toUpperCase()) {
    case 'CONCURRENT_STREAM_LIMIT':
      return 'Tài khoản đang phát vượt số thiết bị cho phép. Vui lòng dừng một thiết bị khác rồi thử lại.';
    case 'RATE_LIMITED':
      return _rateLimitMessage;
    case 'DEVICE_REVOKED':
      return 'Phiên đăng nhập trên thiết bị này đã bị thu hồi. Vui lòng đăng nhập lại.';
    case 'SUBSCRIPTION_REQUIRED':
      return 'Nội dung này yêu cầu gói thành viên phù hợp.';
    case 'EPISODE_LOCKED':
      return 'Tập phim này đang bị khóa. Vui lòng mở khóa để tiếp tục xem.';
    default:
      return null;
  }
}

String? _formatStatusCode(int statusCode) {
  if (statusCode == 0) return _networkErrorMessage;
  if (statusCode == 401) {
    return 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.';
  }
  if (statusCode == 402) {
    return 'Nội dung này yêu cầu nâng cấp gói hoặc mở khóa để xem.';
  }
  if (statusCode == 403) {
    return 'Bạn không có quyền thực hiện thao tác này.';
  }
  if (statusCode == 404) {
    return 'Không tìm thấy dữ liệu yêu cầu.';
  }
  if (statusCode == 408) {
    return _timeoutErrorMessage;
  }
  if (statusCode == 429) {
    return _rateLimitMessage;
  }
  if (statusCode >= 500 && statusCode < 600) {
    return 'Máy chủ đang tạm thời gián đoạn. Vui lòng thử lại sau.';
  }
  return null;
}

String formatUserError(
  Object error, {
  String fallback = _defaultErrorFallback,
}) {
  if (error is TimeoutException) {
    return _timeoutErrorMessage;
  }

  if (error is DomainApiException) {
    final cleaned = _stripTechnicalPrefixes(error.message);
    if (_isFriendlyVietnamese(cleaned)) {
      return cleaned;
    }
    final byCode = _formatApiCode(
      error.code ?? error.details?['code']?.toString(),
    );
    if (byCode != null) return byCode;
    final byStatus = _formatStatusCode(error.statusCode);
    if (byStatus != null) return byStatus;
    return fallback;
  }

  final raw = error.toString();
  final lower = raw.toLowerCase();

  if (lower.contains('timeoutexception') || lower.contains('timed out')) {
    return _timeoutErrorMessage;
  }
  if (lower.contains('socketexception') ||
      lower.contains('clientexception') ||
      lower.contains('connection refused') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection reset') ||
      lower.contains('network is unreachable') ||
      lower.contains('handshakeexception')) {
    return _networkErrorMessage;
  }
  if (lower.contains('libmpv') ||
      lower.contains('exoplayer') ||
      lower.contains('media_err') ||
      lower.contains('hls')) {
    return _playbackErrorMessage;
  }

  final cleaned = _stripTechnicalPrefixes(raw);
  if (_isFriendlyVietnamese(cleaned)) {
    return cleaned;
  }
  return fallback;
}
