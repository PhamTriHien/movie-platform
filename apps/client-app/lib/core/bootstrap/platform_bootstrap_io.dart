import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../platform/platform_info.dart';

void initializePlatformBindings() {
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
}

Future<void> detectAndroidTvEnvironment() async {
  if (!Platform.isAndroid) return;
  try {
    const channel = MethodChannel('com.movieplatform/window_controls');
    final result = await channel.invokeMethod<bool>('isAndroidTv');
    PlatformInfo.setAndroidTv(result == true);
  } catch (_) {}
}
