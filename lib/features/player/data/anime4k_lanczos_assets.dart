import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Only replace the two known *geometric* v4.0.1 passes, never an externally
/// supplied custom shader or a neural tap because it happens to use filtering.
/// Accept the verified release file and its LF equivalent.
String? autoPreLanczosAsset(String name, String digest) =>
    switch ((name, digest)) {
      (
        'Anime4K_AutoDownscalePre_x2.glsl',
        '9141668ced0b26512253e6396e805820716f35b57c92950d9da489f8b96a7ba4' ||
            '8c58291740146bd766a4d73f132775a797fe80f7d07919b5d767e27a5dc85656',
      ) =>
        'assets/video_scalers/AutoPre-x2.glsl',
      (
        'Anime4K_AutoDownscalePre_x4.glsl',
        'dadb7b713cfa1d810c55b5deff616072f3390e546fed1e6a54f80ea555f7b95d' ||
            '5af62d8cd844916dc1126613e13bad3beab195787f93a71200b47c6ec78f2e41',
      ) =>
        'assets/video_scalers/AutoPre-x4.glsl',
      _ => null,
    };

final _paths = <String, Future<String>>{};

Future<String> materializeAnime4kAutoPre(String asset) async {
  final future = _paths.putIfAbsent(asset, () async {
    final raw = await rootBundle.load(asset);
    final bytes = Uint8List.sublistView(raw);
    final hash = sha256.convert(bytes).toString();
    final dir = Directory(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'shader-cache',
        'aw-lanczos3',
      ),
    );
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, '$hash-${p.basename(asset)}'));
    if (await file.exists() &&
        sha256.convert(await file.readAsBytes()).toString() == hash) {
      return file.path;
    }
    final temp = await dir.createTemp('staging-');
    try {
      final staging = File(p.join(temp.path, 'shader.glsl'));
      await staging.writeAsBytes(bytes);
      try {
        await staging.rename(file.path);
      } on FileSystemException {
        // Another isolate/process may have won the content-addressed install.
        if (!await file.exists() ||
            sha256.convert(await file.readAsBytes()).toString() != hash)
          rethrow;
      }
    } finally {
      await temp.delete(recursive: true);
    }
    return file.path;
  });
  try {
    return await future;
  } catch (_) {
    if (identical(_paths[asset], future)) _paths.remove(asset);
    rethrow;
  }
}
