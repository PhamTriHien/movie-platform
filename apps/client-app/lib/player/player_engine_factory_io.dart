import 'dart:io';

import 'android_media3_player_engine.dart';
import 'app_player_engine.dart';
import 'desktop_mpv_player_engine.dart';

AppPlayerEngine createPlatformPlayerEngine() {
  if (Platform.isAndroid) {
    return AndroidMedia3PlayerEngine();
  }
  return DesktopMpvPlayerEngine();
}
