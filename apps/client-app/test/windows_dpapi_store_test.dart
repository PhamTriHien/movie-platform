import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:movie_client_app/data/services/secure_key_value_store.dart';
import 'package:path/path.dart' as p;

void main() {
  group(
    'WindowsDpapiSecureStore',
    skip: !Platform.isWindows,
    () {
      late Directory tempDir;
      late WindowsDpapiSecureStore store;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('dpapi_store_test_');
        store = WindowsDpapiSecureStore(
          storageFileProvider: () async =>
              File(p.join(tempDir.path, 'secure_store.dpapi')),
        );
      });

      tearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      test('protectBytes and unprotectBytes round-trip via Win32 crypt32.dll',
          () {
        final plain = Uint8List.fromList(
          utf8.encode('jwt_refresh_token_secret_payload_12345'),
        );
        final protected = store.protectBytes(plain);

        expect(protected, isNotEmpty);
        expect(protected, isNot(equals(plain)));

        final restored = store.unprotectBytes(protected);
        expect(restored, equals(plain));
      });

      test('read, write, concurrent write, and delete persist DPAPI file',
          () async {
        expect(await store.read(key: 'missing'), isNull);

        await Future.wait([
          store.write(key: 'k1', value: 'v1'),
          store.write(key: 'k2', value: 'v2'),
        ]);

        expect(await store.read(key: 'k1'), equals('v1'));
        expect(await store.read(key: 'k2'), equals('v2'));

        final dpapiFile = File(p.join(tempDir.path, 'secure_store.dpapi'));
        expect(await dpapiFile.exists(), isTrue);
        final rawFileBytes = await dpapiFile.readAsBytes();
        expect(utf8.decode(rawFileBytes, allowMalformed: true), isNot(contains('v1')));

        await store.write(key: 'k1', value: 'v1_updated');
        expect(await store.read(key: 'k1'), equals('v1_updated'));

        await store.delete(key: 'k1');
        expect(await store.read(key: 'k1'), isNull);
        expect(await store.read(key: 'k2'), equals('v2'));
      });
    },
  );
}
