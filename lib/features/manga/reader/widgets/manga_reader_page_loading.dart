import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

double mangaReaderPageLoadingExtent(Size viewport) => viewport.height * 0.8;

double? mangaReaderChunkProgress(ImageChunkEvent? progress) {
  final total = progress?.expectedTotalBytes;
  if (progress == null || total == null || total <= 0) return null;
  final loaded = progress.cumulativeBytesLoaded;
  if (loaded <= 0) return null;
  return (loaded / total).clamp(0.0, 1.0).toDouble();
}

class MangaReaderPageLoadingPlaceholder extends StatelessWidget {
  const MangaReaderPageLoadingPlaceholder({super.key, this.progress});

  final double? progress;

  @override
  Widget build(BuildContext context) {
    final loadingLabel = appText(
      context,
      english: 'Loading page',
      arabic: 'جارٍ تحميل الصفحة',
    );
    // When progress is unknown, keep the same named loading status without
    // running a repeating ticker for readers who prefer less movement.
    final stillPending =
        progress == null &&
        (MediaQuery.reduceMotionOf(context) ||
            MediaQuery.disableAnimationsOf(context));
    return SizedBox(
      key: const ValueKey<String>('manga-reader-page-loading-placeholder'),
      width: double.infinity,
      height: mangaReaderPageLoadingExtent(MediaQuery.sizeOf(context)),
      child: Center(
        child: stillPending
            ? Semantics(
                container: true,
                excludeSemantics: true,
                role: SemanticsRole.loadingSpinner,
                label: loadingLabel,
                child: Icon(
                  Icons.hourglass_top_rounded,
                  color:
                      ProgressIndicatorTheme.of(context).color ??
                      Theme.of(context).colorScheme.primary,
                ),
              )
            : CircularProgressIndicator(
                value: progress,
                // Avoid broadcasting each update while the reader scrolls
                // past several pending pages.
                semanticsLabel: loadingLabel,
              ),
      ),
    );
  }
}
