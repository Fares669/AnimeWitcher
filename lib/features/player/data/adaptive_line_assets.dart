// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:isolate';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'adaptive_line_source.dart';
import 'verified_video_asset.dart';

/// Separate from downloaded user shader folders; never edits upstream weights.
/// Content-addressed path also makes level/revision a native pipeline key.
Future<String?> adaptiveLinePath(
  AdaptiveLines level, {
  Directory? cacheRoot,
}) async {
  if (level == AdaptiveLines.off) return null;
  final cache = (cacheRoot ?? await getTemporaryDirectory()).path;
  return Isolate.run(() {
    final bytes = utf8.encode(adaptiveLineShader(level));
    final hash = sha256.convert(bytes).toString();
    return publishVerifiedVideoAsset(
      p.join(
        cache,
        'aw_adaptive_lines',
        hash,
        'AdaptiveLines_${level.name}.glsl',
      ),
      bytes,
      hash,
    );
  });
}

String adaptivePipelineIdentity(String base, AdaptiveLines level) =>
    level == AdaptiveLines.off
    ? base
    : '$base/$adaptiveLinePassName/${level.name}';

/// Register after the upstream Clamp statistics so their MAIN passes always
/// observe the untouched source. PREKERNEL still clamps after restoration.
List<String> classicLinePaths(
  String directory,
  List<String> files,
  String? line,
) {
  return insertAdaptiveLine(
    [for (final f in files) p.join(directory, f)],
    files,
    line,
  );
}

/// Accept materialized mpv paths separately from the original shader names;
/// never split an escaped --glsl-shaders string.
List<String> insertAdaptiveLine(
  List<String> paths,
  List<String> names,
  String? line,
) => [
  if (line != null &&
      (names.isEmpty || names.first != 'Anime4K_Clamp_Highlights.glsl'))
    line,
  for (var i = 0; i < paths.length; i++) ...[
    paths[i],
    if (i == 0 &&
        line != null &&
        names.isNotEmpty &&
        names.first == 'Anime4K_Clamp_Highlights.glsl')
      line,
  ],
];
