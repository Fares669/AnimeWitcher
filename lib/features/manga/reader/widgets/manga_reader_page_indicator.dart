// Adapted from Mangayomi's PageIndicator (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

String mangaReaderPageSemantics(
  String label,
  int count, {
  bool english = false,
}) {
  if (english) {
    return label.contains('-')
        ? 'Pages ${label.replaceFirst('-', ' to ')} of $count'
        : 'Page $label of $count';
  }
  return label.contains('-')
      ? 'الصفحتان ${label.replaceFirst('-', ' إلى ')} من $count'
      : 'الصفحة $label من $count';
}

class MangaReaderPageIndicator extends StatelessWidget {
  const MangaReaderPageIndicator({
    super.key,
    required this.visible,
    required this.currentPage,
    required this.totalPages,
    this.currentLabel,
  });

  final bool visible;
  final int currentPage;
  final int totalPages;
  final String? currentLabel;

  @override
  Widget build(BuildContext context) {
    if (!visible || totalPages <= 0) return const SizedBox.shrink();
    final label = currentLabel ?? currentPage.toString();
    // This is a visual readout, not another control on top of the page.
    // Ignore pointer hits but keep the non-interactive announcement.
    return IgnorePointer(
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(horizontal: 8),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Semantics(
            label: mangaReaderPageSemantics(
              label,
              totalPages,
              english: appUsesEnglish(context),
            ),
            textDirection: appUsesEnglish(context)
                ? TextDirection.ltr
                : TextDirection.rtl,
            excludeSemantics: true,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.68),
                  borderRadius: BorderRadius.circular(14),
                ),
                // Keep the entire page range together at large text sizes.
                // Only scale down when it cannot fit across the safe width.
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '$label/$totalPages',
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
