import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'secure_key_value_store_interface.dart';

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptProtectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

class WindowsDpapiSecureStore implements SecureKeyValueStore {
  WindowsDpapiSecureStore({
    Future<File> Function()? storageFileProvider,
  }) : _storageFileProvider = storageFileProvider ?? _defaultStorageFile;

  static const int _cryptProtectUiForbidden = 0x01;

  final Future<File> Function() _storageFileProvider;
  Future<void> _queue = Future<void>.value();

  late final DynamicLibrary _crypt32 = DynamicLibrary.open('crypt32.dll');
  late final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

  late final _CryptProtectDataDart _cryptProtectData = _crypt32
      .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
        'CryptProtectData',
      );
  late final _CryptUnprotectDataDart _cryptUnprotectData = _crypt32
      .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
        'CryptUnprotectData',
      );
  late final _LocalFreeDart _localFree = _kernel32
      .lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');

  static Future<File> _defaultStorageFile() async {
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, 'secure_store.dpapi'));
  }

  Uint8List protectBytes(Uint8List plainBytes) {
    final inData = plainBytes.isEmpty
        ? calloc<Uint8>(1)
        : calloc<Uint8>(plainBytes.length);
    if (plainBytes.isNotEmpty) {
      inData.asTypedList(plainBytes.length).setAll(0, plainBytes);
    }

    final blobIn = calloc<_DataBlob>();
    final blobOut = calloc<_DataBlob>();
    try {
      blobIn.ref.cbData = plainBytes.length;
      blobIn.ref.pbData = inData;

      final ok = _cryptProtectData(
        blobIn,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        blobOut,
      );
      if (ok == 0) {
        throw const FileSystemException('Win32 CryptProtectData failed');
      }
      final length = blobOut.ref.cbData;
      return Uint8List.fromList(blobOut.ref.pbData.asTypedList(length));
    } finally {
      if (blobOut.ref.pbData != nullptr) {
        _localFree(blobOut.ref.pbData.cast<Void>());
      }
      calloc.free(inData);
      calloc.free(blobIn);
      calloc.free(blobOut);
    }
  }

  Uint8List unprotectBytes(Uint8List protectedBytes) {
    if (protectedBytes.isEmpty) {
      return Uint8List(0);
    }

    final inData = calloc<Uint8>(protectedBytes.length);
    inData.asTypedList(protectedBytes.length).setAll(0, protectedBytes);

    final blobIn = calloc<_DataBlob>();
    final blobOut = calloc<_DataBlob>();
    try {
      blobIn.ref.cbData = protectedBytes.length;
      blobIn.ref.pbData = inData;

      final ok = _cryptUnprotectData(
        blobIn,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        blobOut,
      );
      if (ok == 0) {
        throw const FileSystemException('Win32 CryptUnprotectData failed');
      }
      final length = blobOut.ref.cbData;
      return Uint8List.fromList(blobOut.ref.pbData.asTypedList(length));
    } finally {
      if (blobOut.ref.pbData != nullptr) {
        _localFree(blobOut.ref.pbData.cast<Void>());
      }
      calloc.free(inData);
      calloc.free(blobIn);
      calloc.free(blobOut);
    }
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (err, st) {
        completer.completeError(err, st);
      }
    });
    return completer.future;
  }

  Future<Map<String, String>> _loadMap() async {
    final file = await _storageFileProvider();
    if (!await file.exists()) {
      return <String, String>{};
    }
    final encrypted = await file.readAsBytes();
    if (encrypted.isEmpty) {
      return <String, String>{};
    }
    final decrypted = unprotectBytes(encrypted);
    final decoded = jsonDecode(utf8.decode(decrypted));
    if (decoded is! Map) {
      return <String, String>{};
    }
    return decoded.map(
      (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
    );
  }

  Future<void> _saveMap(Map<String, String> values) async {
    final file = await _storageFileProvider();
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final encoded = Uint8List.fromList(utf8.encode(jsonEncode(values)));
    final encrypted = protectBytes(encoded);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(encrypted, flush: true);
    await tmp.rename(file.path);
  }

  @override
  Future<String?> read({required String key}) {
    return _synchronized(() async {
      final map = await _loadMap();
      return map[key];
    });
  }

  @override
  Future<void> write({required String key, required String? value}) {
    return _synchronized(() async {
      final map = await _loadMap();
      if (value == null) {
        map.remove(key);
      } else {
        map[key] = value;
      }
      await _saveMap(map);
    });
  }

  @override
  Future<void> delete({required String key}) {
    return _synchronized(() async {
      final map = await _loadMap();
      if (map.remove(key) != null) {
        await _saveMap(map);
      }
    });
  }
}

class AndroidKeystoreSecureStore implements SecureKeyValueStore {
  static const MethodChannel _channel = MethodChannel(
    'com.movieplatform/secure_storage',
  );

  @override
  Future<String?> read({required String key}) async {
    return _channel.invokeMethod<String>('read', {'key': key});
  }

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      await delete(key: key);
      return;
    }
    await _channel.invokeMethod<void>('write', {
      'key': key,
      'value': value,
    });
  }

  @override
  Future<void> delete({required String key}) async {
    await _channel.invokeMethod<void>('delete', {'key': key});
  }
}

class PosixEncryptedFileSecureStore implements SecureKeyValueStore {
  PosixEncryptedFileSecureStore({
    Future<Directory> Function()? rootProvider,
  }) : _rootProvider = rootProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _rootProvider;
  final AesGcm _aesGcm = AesGcm.with256bits();
  Future<void> _queue = Future<void>.value();

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (err, st) {
        completer.completeError(err, st);
      }
    });
    return completer.future;
  }

  Future<SecretKey> _getOrCreateKey(Directory dir) async {
    final keyFile = File(p.join(dir.path, '.store_key'));
    if (await keyFile.exists()) {
      final raw = await keyFile.readAsBytes();
      if (raw.length == 32) {
        return SecretKey(raw);
      }
    }
    final keyData = SecretKeyData.random(length: 32);
    final rawBytes = await keyData.extractBytes();
    await keyFile.writeAsBytes(rawBytes, flush: true);
    if (!Platform.isWindows) {
      await Process.run('chmod', ['600', keyFile.path]);
    }
    return SecretKey(rawBytes);
  }

  Future<Map<String, String>> _loadMap() async {
    final dir = await _rootProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final dataFile = File(p.join(dir.path, 'secure_store.enc'));
    if (!await dataFile.exists()) {
      return <String, String>{};
    }
    final packed = await dataFile.readAsBytes();
    if (packed.length < 28) {
      return <String, String>{};
    }
    final key = await _getOrCreateKey(dir);
    final nonce = packed.sublist(0, 12);
    final mac = Mac(packed.sublist(12, 28));
    final cipherText = packed.sublist(28);
    final clear = await _aesGcm.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: mac),
      secretKey: key,
    );
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map) {
      return <String, String>{};
    }
    return decoded.map(
      (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
    );
  }

  Future<void> _saveMap(Map<String, String> values) async {
    final dir = await _rootProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final key = await _getOrCreateKey(dir);
    final nonce = _aesGcm.newNonce();
    final box = await _aesGcm.encrypt(
      utf8.encode(jsonEncode(values)),
      secretKey: key,
      nonce: nonce,
    );
    final packed = BytesBuilder(copy: false)
      ..add(box.nonce)
      ..add(box.mac.bytes)
      ..add(box.cipherText);
    final dataFile = File(p.join(dir.path, 'secure_store.enc'));
    await dataFile.writeAsBytes(packed.toBytes(), flush: true);
  }

  @override
  Future<String?> read({required String key}) {
    return _synchronized(() async {
      final map = await _loadMap();
      return map[key];
    });
  }

  @override
  Future<void> write({required String key, required String? value}) {
    return _synchronized(() async {
      final map = await _loadMap();
      if (value == null) {
        map.remove(key);
      } else {
        map[key] = value;
      }
      await _saveMap(map);
    });
  }

  @override
  Future<void> delete({required String key}) {
    return _synchronized(() async {
      final map = await _loadMap();
      if (map.remove(key) != null) {
        await _saveMap(map);
      }
    });
  }
}

SecureKeyValueStore createPlatformSecureStore() {
  if (Platform.isWindows) {
    return WindowsDpapiSecureStore();
  }
  if (Platform.isAndroid) {
    return AndroidKeystoreSecureStore();
  }
  return PosixEncryptedFileSecureStore();
}
