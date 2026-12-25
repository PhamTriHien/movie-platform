import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../platform/platform_info.dart';

Future<bool>? _inFlightLocalApiBootstrap;
DateTime? _lastLocalApiBootstrapFailure;
int? _spawnedLocalApiPid;
const Duration _localApiFailureCooldown = Duration(seconds: 5);

void shutdownOwnedLocalApiServer() {
  final pid = _spawnedLocalApiPid;
  _spawnedLocalApiPid = null;
  if (pid == null) return;
  try {
    Process.killPid(pid);
  } catch (_) {}
}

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

String _joinPath(String base, List<String> segments) {
  final sep = Platform.pathSeparator;
  var result = base;
  for (final seg in segments) {
    if (result.endsWith('/') || result.endsWith('\\')) {
      result = '$result$seg';
    } else {
      result = '$result$sep$seg';
    }
  }
  return result;
}

bool _isValidApiDirectory(String dirPath) {
  final trimmed = dirPath.trim();
  if (trimmed.isEmpty) return false;
  return File(_joinPath(trimmed, const ['src', 'server.js'])).existsSync();
}

String? _walkUpForApiDirectory(Directory startDir) {
  var current = startDir;
  for (var depth = 0; depth <= 7; depth += 1) {
    final nested = _joinPath(current.path, const ['apps', 'api']);
    if (_isValidApiDirectory(nested)) {
      return nested;
    }
    if (_isValidApiDirectory(current.path)) {
      return current.path;
    }
    final parent = current.parent;
    if (parent.path == current.path) break;
    current = parent;
  }
  return null;
}

String? findLocalApiDirectory({
  String? executablePath,
  String? currentDirPath,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final envDir = env['MOVIE_PLATFORM_API_DIR'];
  if (envDir != null && _isValidApiDirectory(envDir)) {
    return envDir.trim();
  }

  final exePath = executablePath ?? Platform.resolvedExecutable;
  final exeDir = File(exePath).parent;
  final pointerFile = File(_joinPath(exeDir.path, const ['api_dir.txt']));
  if (pointerFile.existsSync()) {
    try {
      final pointed = pointerFile.readAsStringSync().trim();
      if (_isValidApiDirectory(pointed)) {
        return pointed;
      }
    } catch (_) {}
  }

  final fromExe = _walkUpForApiDirectory(exeDir);
  if (fromExe != null) {
    return fromExe;
  }

  final cwdPath = currentDirPath ?? Directory.current.path;
  return _walkUpForApiDirectory(Directory(cwdPath));
}

String _resolveNodeBinary() {
  final envBin = Platform.environment['MOVIE_PLATFORM_NODE_BIN']?.trim();
  if (envBin != null && envBin.isNotEmpty) {
    return envBin;
  }
  if (Platform.isWindows) {
    for (final candidate in const [
      r'C:\Program Files\nodejs\node.exe',
      r'C:\Program Files (x86)\nodejs\node.exe',
    ]) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }
  }
  return 'node';
}

Future<bool> _probeApiHealth(Uri healthUri) async {
  HttpClient? client;
  try {
    client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 600);
    final req = await client
        .getUrl(healthUri)
        .timeout(const Duration(milliseconds: 600));
    final res = await req.close().timeout(const Duration(milliseconds: 600));
    await res.drain<void>();
    return res.statusCode == HttpStatus.ok;
  } catch (_) {
    return false;
  } finally {
    client?.close(force: true);
  }
}

Future<bool> ensureLocalApiServerRunning({required String apiBaseUrl}) {
  if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    return Future<bool>.value(false);
  }
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return Future<bool>.value(false);
  }

  final uri = Uri.tryParse(apiBaseUrl.trim());
  if (uri == null || uri.scheme.toLowerCase() != 'http') {
    return Future<bool>.value(false);
  }
  final host = uri.host.toLowerCase();
  if (host != 'localhost' && host != '127.0.0.1') {
    return Future<bool>.value(false);
  }

  final inFlight = _inFlightLocalApiBootstrap;
  if (inFlight != null) {
    return inFlight;
  }

  final lastFailure = _lastLocalApiBootstrapFailure;
  if (lastFailure != null &&
      DateTime.now().difference(lastFailure) < _localApiFailureCooldown) {
    return Future<bool>.value(false);
  }

  final port = uri.hasPort ? uri.port : 4000;
  final healthUri = Uri(
    scheme: 'http',
    host: host,
    port: port,
    path: '/v1/health',
  );

  final future = _bootstrapLocalApi(healthUri, port).then((ok) {
    _lastLocalApiBootstrapFailure = ok ? null : DateTime.now();
    return ok;
  }).whenComplete(() {
    _inFlightLocalApiBootstrap = null;
  });

  _inFlightLocalApiBootstrap = future;
  return future;
}

Future<bool> _bootstrapLocalApi(Uri healthUri, int port) async {
  if (await _probeApiHealth(healthUri)) {
    return true;
  }

  final apiDir = findLocalApiDirectory();
  if (apiDir == null) {
    return false;
  }

  try {
    final process = await Process.start(
      _resolveNodeBinary(),
      const ['src/server.js'],
      workingDirectory: apiDir,
      mode: ProcessStartMode.detached,
      runInShell: false,
      includeParentEnvironment: true,
      environment: {'PORT': '$port'},
    );
    _spawnedLocalApiPid = process.pid;
  } catch (_) {
    return false;
  }

  final deadline = DateTime.now().add(const Duration(milliseconds: 6000));
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (await _probeApiHealth(healthUri)) {
      return true;
    }
  }
  return false;
}
