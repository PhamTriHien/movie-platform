import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:movie_client_app/core/bootstrap/platform_bootstrap_io.dart';
import 'package:movie_client_app/data/services/api_client.dart';

void main() {
  group('ApiClient local connection recovery', () {
    test('retries once and succeeds when recovery reports true', () async {
      var httpCalls = 0;
      var recoveryCalls = 0;
      final client = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async {
          httpCalls += 1;
          if (httpCalls == 1) {
            throw http.ClientException(
              'The remote computer refused the network connection.',
            );
          }
          return http.Response(jsonEncode({'ok': true}), 200);
        }),
        onLocalConnectionRefused: (baseUrl) async {
          recoveryCalls += 1;
          expect(baseUrl, 'http://localhost:4000');
          return true;
        },
      );

      final result = await client.getJson('/v1/health', authenticated: false);

      expect(result, {'ok': true});
      expect(httpCalls, 2);
      expect(recoveryCalls, 1);
    });

    test('does not retry when recovery returns false', () async {
      var httpCalls = 0;
      var recoveryCalls = 0;
      final client = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async {
          httpCalls += 1;
          throw http.ClientException('connection refused');
        }),
        onLocalConnectionRefused: (_) async {
          recoveryCalls += 1;
          return false;
        },
      );

      await expectLater(
        () => client.getJson('/v1/health', authenticated: false),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 0),
        ),
      );
      expect(httpCalls, 1);
      expect(recoveryCalls, 1);
    });

    test('stops after one retry when retry still fails', () async {
      var httpCalls = 0;
      var recoveryCalls = 0;
      final client = ApiClient(
        baseUrl: 'http://localhost:4000',
        httpClient: MockClient((_) async {
          httpCalls += 1;
          throw http.ClientException('connection refused');
        }),
        onLocalConnectionRefused: (_) async {
          recoveryCalls += 1;
          return true;
        },
      );

      await expectLater(
        () => client.getJson('/v1/health', authenticated: false),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 0),
        ),
      );
      expect(httpCalls, 2);
      expect(recoveryCalls, 1);
    });
  });

  group('findLocalApiDirectory', () {
    Directory createTempWorkspace() {
      final dir = Directory.systemTemp.createTempSync('movie_api_dir_test_');
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });
      return dir;
    }

    Directory createMockApiDir(Directory root, List<String> subSegments) {
      final sep = Platform.pathSeparator;
      final apiPath = ([root.path, ...subSegments]).join(sep);
      final srcDir = Directory('$apiPath${sep}src')..createSync(recursive: true);
      File('${srcDir.path}${sep}server.js').writeAsStringSync('// stub');
      return Directory(apiPath);
    }

    test('resolves via MOVIE_PLATFORM_API_DIR environment variable', () {
      final temp = createTempWorkspace();
      final apiDir = createMockApiDir(temp, const ['custom_api']);
      final exeDir = Directory('${temp.path}${Platform.pathSeparator}bin')
        ..createSync();
      final exePath = '${exeDir.path}${Platform.pathSeparator}app.exe';

      final resolved = findLocalApiDirectory(
        executablePath: exePath,
        currentDirPath: temp.path,
        environment: {'MOVIE_PLATFORM_API_DIR': apiDir.path},
      );

      expect(resolved, apiDir.path);
    });

    test('resolves via api_dir.txt next to executable', () {
      final temp = createTempWorkspace();
      final apiDir = createMockApiDir(temp, const ['pointed_api']);
      final exeDir = Directory('${temp.path}${Platform.pathSeparator}app')
        ..createSync();
      final sep = Platform.pathSeparator;
      File('${exeDir.path}${sep}api_dir.txt')
          .writeAsStringSync('  ${apiDir.path}\r\n');
      final exePath = '${exeDir.path}${sep}movie_client_app.exe';

      final resolved = findLocalApiDirectory(
        executablePath: exePath,
        currentDirPath: exeDir.path,
        environment: const {},
      );

      expect(resolved, apiDir.path);
    });

    test('resolves via upward apps/api/src/server.js walk', () {
      final temp = createTempWorkspace();
      final apiDir = createMockApiDir(temp, const ['apps', 'api']);
      final sep = Platform.pathSeparator;
      final nestedExeDir = Directory(
        '${temp.path}${sep}apps${sep}client-app${sep}build${sep}windows${sep}x64',
      )..createSync(recursive: true);
      final exePath = '${nestedExeDir.path}${sep}movie_client_app.exe';

      final resolved = findLocalApiDirectory(
        executablePath: exePath,
        currentDirPath: nestedExeDir.path,
        environment: const {},
      );

      expect(resolved, apiDir.path);
    });
  });

  group('resolveNodeBinary', () {
    Directory createTempDir() {
      final dir = Directory.systemTemp.createTempSync('movie_node_bin_test_');
      addTearDown(() {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });
      return dir;
    }

    test('honors MOVIE_PLATFORM_NODE_BIN override', () {
      expect(
        resolveNodeBinary(
          environment: const {'MOVIE_PLATFORM_NODE_BIN': r'D:\custom\node.exe'},
          isWindowsOverride: true,
        ),
        r'D:\custom\node.exe',
      );
    });

    test('probes NVM_SYMLINK, Volta, fnm_multishells, and Scoop on Windows',
        () {
      final sep = Platform.pathSeparator;

      final nvmDir = createTempDir();
      final nvmNode = File('${nvmDir.path}${sep}node.exe')
        ..writeAsStringSync('');
      expect(
        resolveNodeBinary(
          environment: {'NVM_SYMLINK': nvmDir.path},
          isWindowsOverride: true,
        ),
        nvmNode.path,
      );

      final voltaHome = createTempDir();
      final voltaBin = Directory('${voltaHome.path}$sep.volta${sep}bin')
        ..createSync(recursive: true);
      final voltaNode = File('${voltaBin.path}${sep}node.exe')
        ..writeAsStringSync('');
      expect(
        resolveNodeBinary(
          environment: {'USERPROFILE': voltaHome.path},
          isWindowsOverride: true,
        ),
        voltaNode.path,
      );

      final localApp = createTempDir();
      final fnmShell = Directory(
        '${localApp.path}${sep}fnm_multishells${sep}12345_shell',
      )..createSync(recursive: true);
      final fnmNode = File('${fnmShell.path}${sep}node.exe')
        ..writeAsStringSync('');
      expect(
        resolveNodeBinary(
          environment: {'LOCALAPPDATA': localApp.path},
          isWindowsOverride: true,
        ),
        fnmNode.path,
      );

      final scoopHome = createTempDir();
      final scoopShims = Directory('${scoopHome.path}${sep}scoop${sep}shims')
        ..createSync(recursive: true);
      final scoopNode = File('${scoopShims.path}${sep}node.exe')
        ..writeAsStringSync('');
      expect(
        resolveNodeBinary(
          environment: {'USERPROFILE': scoopHome.path},
          isWindowsOverride: true,
        ),
        scoopNode.path,
      );
    });
  });
}
