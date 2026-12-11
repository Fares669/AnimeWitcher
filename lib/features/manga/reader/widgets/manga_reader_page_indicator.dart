// Adapted from Mangayomi's PageIndicator (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'package:flutter/material.dart';

String mangaReaderPageSemantics(String label, int count) => label.contains('-')
    ? 'الصفحتان ${label.replaceFirst('-', ' إلى ')} من $count'
    : 'الصفحة $label من $count';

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
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.68),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              '$label/$totalPages',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
              semanticsLabel: mangaReaderPageSemantics(label, totalPages),
            ),
          ),
        ),
      ),
    );
  }
}
