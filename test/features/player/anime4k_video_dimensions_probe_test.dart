import 'package:animewitcher/features/player/data/anime4k_video_dimensions_probe.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'does not request drawable dimensions when source never exists',
    () async {
      final reads = <String>[];
      final result = await probeAnime4kVideoDimensions(
        readPositiveProperty: (name) async {
          reads.add(name);
          return null;
        },
        isDisposed: () => false,
        retryDelay: Duration.zero,
      );
      expect(result, isNull);
      expect(reads, [
        for (var i = 0; i < 5; i++) ...['width', 'height'],
      ]);
    },
  );

  test('uses the drawable from the same attempt as the first source', () async {
    final reads = <String>[];
    final result = await probeAnime4kVideoDimensions(
      readPositiveProperty: (name) async {
        reads.add(name);
        if (reads.length <= 2) return null;
        return switch (name) {
          'width' => 1920,
          'height' => 1080,
          'dwidth' => 1280,
          'dheight' => 720,
          _ => throw StateError(name),
        };
      },
      isDisposed: () => false,
      retryDelay: Duration.zero,
    );
    expect(reads, ['width', 'height', 'width', 'height', 'dwidth', 'dheight']);
    expect(result, (
      sourceWidth: 1920,
      sourceHeight: 1080,
      drawableWidth: 1280,
      drawableHeight: 720,
    ));
  });

  test(
    'abort after the first unsuccessful probe if the route closes',
    () async {
      final reads = <String>[];
      final result = await probeAnime4kVideoDimensions(
        readPositiveProperty: (name) async {
          reads.add(name);
          return null;
        },
        isDisposed: () => true,
        retryDelay: Duration.zero,
      );
      expect(result, isNull);
      expect(reads, ['width', 'height']);
    },
  );
}
