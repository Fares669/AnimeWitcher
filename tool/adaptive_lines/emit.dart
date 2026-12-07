// Emit the actual application shaders, not a separately implemented reference.
import 'dart:io';

import '../../lib/features/player/data/adaptive_line_source.dart';
import '../../lib/features/player/data/cunny_legacy_gl.dart';
import '../../lib/features/player/data/hybrid_shader_source.dart';
import '../../lib/features/player/data/upscaling_preferences.dart';

void main(List<String> args) {
  final out = Directory(args.single);
  final root = File.fromUri(Platform.script).parent.parent.parent.path;
  for (final l in AdaptiveLines.values.skip(1)) {
    File('${out.path}/Adaptive-${l.index}.glsl')
        .writeAsStringSync(adaptiveLineShader(l));
  }
  final restore = File(
    '$root/assets/anime4k-preview/Anime4K_Restore_CNN_S.glsl',
  ).readAsStringSync();
  final nvl = File('$root/assets/cunny/nvl/float/CuNNy2-fast-NVL.glsl')
      .readAsStringSync();
  File('${out.path}/Hybrid.glsl').writeAsStringSync(
    buildHybridShaderSource(
      restore,
      preset: CunnyPreset.balanced,
      nvl: cunnyLegacyGlSource(nvl),
      colorMatrix: 'bt.709',
      colorRange: 'full',
    ),
  );
}
