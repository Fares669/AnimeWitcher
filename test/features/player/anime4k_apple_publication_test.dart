import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Anime4K Apple frame publication', () {
    test('identity writes in-place; differently sized output publishes without a second blit', () {
      final runtime = File('native/anime4k_metal/Anime4KMetalRuntime.swift')
          .readAsStringSync();
      final bridge = File('native/anime4k_metal/Anime4KMediaKitBridge.swift')
          .readAsStringSync();

      expect(
        runtime,
        contains('destinationPixelBuffer:'),
        reason: 'The runtime needs an explicit destination so its final copy can write directly into media_kit ownership.',
      );
      expect(
        bridge,
        contains('destinationPixelBuffer: sameGrid ? pixelBuffer : nil'),
        reason: 'Identity keeps the source CVPixelBuffer. A different size must use the runtime output pool, not overwrite the source.',
      );
      expect(
        runtime,
        contains('CVPixelBufferPoolCreatePixelBufferWithAuxAttributes'),
      );
      final patch = File('scripts/anime4k_source_grid_patch.rb')
          .readAsStringSync();
      expect(patch, contains('pushAsReady(textureContext!, output: enhanced)'));
      expect(patch, contains('passRetained(frame.output ??'));
      expect(patch, contains('let frame = textureContexts.published'));

      expect(
        bridge,
        isNot(contains('copyProcessedFrame(')),
        reason: 'A second full-frame Metal blit delays publication and can starve media_kit triple buffering.',
      );
      expect(
        bridge,
        isNot(contains('copyQueue')),
        reason: 'The hot publication path must not own a second Metal command queue.',
      );
    });
  });
}
