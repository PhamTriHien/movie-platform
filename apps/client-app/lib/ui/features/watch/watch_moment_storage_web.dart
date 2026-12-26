import 'dart:typed_data';

import 'package:flutter/widgets.dart';

bool get supportsMomentSnapshotStorage => false;

Future<String?> saveMomentSnapshotBytes(
  String momentId,
  Uint8List bytes,
) async =>
    null;

Future<void> deleteMomentSnapshotFile(String? path) async {}

Widget? buildMomentThumbnailWidget(
  String? path, {
  double width = 64,
  double height = 38,
}) =>
    null;
