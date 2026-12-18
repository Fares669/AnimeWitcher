import 'package:flutter/material.dart';

import '../../core/utils/localized_text.dart';

/// Marks filler episodes consistently in the episode and downloads lists.
Widget buildEpisodeFillerBadge() => const _EpisodeFillerBadge();

class _EpisodeFillerBadge extends StatelessWidget {
  const _EpisodeFillerBadge();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: const Color(0xFFD32F2F),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      appText(context, english: 'Filler', arabic: 'فلر'),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 10,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}
