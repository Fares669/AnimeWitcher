// Adapted from Mangayomi's ReaderAutoScrollButton (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

class MangaReaderAutoScrollButton extends StatelessWidget {
  const MangaReaderAutoScrollButton({
    super.key,
    required this.isContinuousMode,
    required this.isUiVisible,
    required this.enabled,
    required this.isPlaying,
    required this.onToggle,
  });

  final bool isContinuousMode;
  final bool isUiVisible;
  final bool enabled;
  final bool isPlaying;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    if (!isContinuousMode || isUiVisible || !enabled) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.bottomRight,
      child: IconButton(
        tooltip: isPlaying
            ? appText(
                context,
                english: 'Pause auto-scroll',
                arabic: 'إيقاف التمرير التلقائي مؤقتًا',
              )
            : appText(
                context,
                english: 'Start auto-scroll',
                arabic: 'تشغيل التمرير التلقائي',
              ),
        // Keep the control visible over both white paper and dark artwork.
        style: IconButton.styleFrom(
          backgroundColor: const Color(0xB3000000),
          foregroundColor: Colors.white,
        ),
        onPressed: onToggle,
        icon: Icon(isPlaying ? Icons.pause_circle : Icons.play_circle),
      ),
    );
  }
}
