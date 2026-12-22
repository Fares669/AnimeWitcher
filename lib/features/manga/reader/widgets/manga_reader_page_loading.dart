import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../../../../core/services/notification_service.dart';
import '../../../../core/widgets/m3_feedback_pill.dart';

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

/// Keeps the same page extent and retry action in paged and continuous modes.
class MangaReaderPageLoadFailure extends StatelessWidget {
  const MangaReaderPageLoadFailure({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: mangaReaderPageLoadingExtent(MediaQuery.sizeOf(context)),
    child: Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            M3FeedbackPill(
              message: appText(
                context,
                english: 'Could not load this page.',
                arabic: 'تعذّر تحميل هذه الصفحة.',
              ),
              type: ToastType.error,
              icon: Icons.broken_image_outlined,
              blurBackdrop: false,
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(context, english: 'Retry', arabic: 'إعادة المحاولة'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
