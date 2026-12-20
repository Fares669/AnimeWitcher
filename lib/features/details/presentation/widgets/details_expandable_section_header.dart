import 'package:flutter/material.dart';

import 'details_rotating_arrow.dart';

/// Builds a section toggle that repaints its ink and arrow independently.
Widget buildDetailsExpandableSectionHeader({
  required Key toggleKey,
  required String title,
  required TextStyle? titleStyle,
  required bool expanded,
  required VoidCallback onTap,
}) {
  return RepaintBoundary(
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        key: toggleKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: <Widget>[
              Flexible(child: Text(title, style: titleStyle)),
              const SizedBox(width: 6),
              DetailsRotatingArrow(
                icon: Icons.keyboard_arrow_down_rounded,
                flipped: expanded,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
