import 'package:flutter/services.dart';

import '../../core/platform/platform_info.dart';

class VoiceSearchService {
  VoiceSearchService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'com.movieplatform/voice_search';

  final MethodChannel _channel;

  Future<bool> isAvailable() async {
    if (!PlatformInfo.isAndroid) {
      return false;
    }
    try {
      final available = await _channel.invokeMethod<bool>('isAvailable');
      return available == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<String?> listenOnce({
    String language = 'vi-VN',
    String prompt = 'Nói tên phim bạn muốn tìm',
  }) async {
    if (!PlatformInfo.isAndroid) {
      return null;
    }
    try {
      final recognized = await _channel.invokeMethod<String>(
        'startVoiceSearch',
        {
          'language': language,
          'prompt': prompt,
        },
      );
      final trimmed = recognized?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  void cancel() {}
}
