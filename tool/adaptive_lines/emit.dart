// Emit the actual application shaders, not a separately implemented reference.
import 'dart:io';

import '../../lib/features/player/data/adaptive_line_source.dart';

void main(List<String> args) {
  final out = Directory(args.single);
  for (final l in AdaptiveLines.values.skip(1)) {
    File('${out.path}/Adaptive-${l.index}.glsl')
        .writeAsStringSync(adaptiveLineShader(l));
  }
}
