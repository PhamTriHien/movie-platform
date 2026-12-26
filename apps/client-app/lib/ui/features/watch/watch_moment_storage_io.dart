import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

bool get supportsMomentSnapshotStorage => true;

Future<Uint8List> _downscaleMomentSnapshotBytes(
  Uint8List bytes, {
  int maxWidth = 320,
}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width > 0 && descriptor.width <= maxWidth) {
      return bytes;
    }
    codec = await ui.instantiateImageCodec(bytes, targetWidth: maxWidth);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData != null && byteData.lengthInBytes > 0) {
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    }
  } catch (_) {
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
  return bytes;
}

String _sanitizeMomentFileStem(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  if (cleaned.isEmpty) {
    return 'moment_${DateTime.now().microsecondsSinceEpoch}';
  }
  return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
}

Future<String?> saveMomentSnapshotBytes(
  String momentId,
  Uint8List bytes,
) async {
  if (bytes.isEmpty) return null;
  try {
    Directory baseDir;
    try {
      baseDir = await getApplicationSupportDirectory();
    } catch (_) {
      baseDir = Directory.systemTemp;
    }
    final snapshotsDir = Directory(p.join(baseDir.path, 'moment_snapshots'));
    if (!await snapshotsDir.exists()) {
      await snapshotsDir.create(recursive: true);
    }
    final filePath = p.join(
      snapshotsDir.path,
      '${_sanitizeMomentFileStem(momentId)}.png',
    );
    final encodedBytes = await _downscaleMomentSnapshotBytes(bytes);
    final file = File(filePath);
    await file.writeAsBytes(encodedBytes, flush: true);
    return file.path;
  } catch (_) {
    return null;
  }
}

Future<void> deleteMomentSnapshotFile(String? path) async {
  final trimmed = path?.trim();
  if (trimmed == null || trimmed.isEmpty) return;
  try {
    final file = File(trimmed);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}

Widget? buildMomentThumbnailWidget(
  String? path, {
  double width = 64,
  double height = 38,
}) {
  final trimmed = path?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return Image.file(
    File(trimmed),
    width: width,
    height: height,
    cacheWidth: 192,
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}
