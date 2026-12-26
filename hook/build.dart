import 'dart:io';

import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:code_assets/code_assets.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    // The hook is also invoked when code assets are not being built, and
    // reading input.config.code in that case throws, which fails the whole
    // build rather than skipping the native library.
    if (!input.config.buildCodeAssets) return;

    // flutter-tizen reports targetOS as OS.linux without a Tizen rootstrap C
    // compiler, so skip the host-targeted native C++ build when building for
    // Tizen via user define, env var, or targetOS name.
    final skipForTizen =
        Platform.environment['ANIMEWITCHER_TIZEN_BUILD'] == '1' ||
        input.userDefines['skip_subsampling_native'] == true ||
        input.config.code.targetOS.name == 'tizen';
    if (skipForTizen) return;

    final builder = CBuilder.library(
      name: 'subsampling_scale_image_view',
      assetName: 'subsampling_scale_image_view.dart',
      sources: ['lib/ffi/image_decoder.cpp'],
      includes: ['lib/ffi/'],
      libraries: [
        if (input.config.code.targetOS == OS.linux) ...['dl', 'pthread'],
      ],
      flags: [
        if (input.config.code.targetOS == OS.iOS ||
            input.config.code.targetOS == OS.macOS) ...[
          '-framework',
          'CoreFoundation',
          '-framework',
          'CoreGraphics',
          '-framework',
          'ImageIO',
        ],
      ],
    );

    await builder.run(input: input, output: output);
  });
}
