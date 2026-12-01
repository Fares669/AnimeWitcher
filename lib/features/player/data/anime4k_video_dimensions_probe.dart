import 'dart:async';

typedef Anime4kVideoDimensions = ({
  int sourceWidth,
  int sourceHeight,
  int? drawableWidth,
  int? drawableHeight,
});

/// Drawable dimensions only matter once mpv reports the decoded video size.
Future<Anime4kVideoDimensions?> probeAnime4kVideoDimensions({
  required Future<int?> Function(String name) readPositiveProperty,
  required bool Function() isDisposed,
  int maxAttempts = 5,
  Duration retryDelay = const Duration(milliseconds: 60),
}) async {
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    final sourceWidth = await readPositiveProperty('width');
    final sourceHeight = await readPositiveProperty('height');
    if (sourceWidth != null && sourceHeight != null) {
      final drawableWidth = await readPositiveProperty('dwidth');
      final drawableHeight = await readPositiveProperty('dheight');
      return (
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
        drawableWidth: drawableWidth,
        drawableHeight: drawableHeight,
      );
    }
    await Future<void>.delayed(retryDelay);
    if (isDisposed()) return null;
  }
  return null;
}
