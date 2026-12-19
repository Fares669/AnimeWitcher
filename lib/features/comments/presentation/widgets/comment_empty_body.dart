import 'package:flutter/material.dart';

import '../../../../shared/widgets/mouse_drag_refresh_indicator.dart';

/// Keeps pull-to-refresh available after a comment or review list loads empty.
Widget buildCommentEmptyBody(
  BuildContext context, {
  required double topInset,
  required String message,
  required RefreshCallback onRefresh,
}) {
  return MouseDragRefreshIndicator(
    onRefresh: onRefresh,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(top: topInset),
      children: [
        SizedBox(height: MediaQuery.sizeOf(context).height * 0.25),
        Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    ),
  );
}
