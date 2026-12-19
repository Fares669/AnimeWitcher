import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

/// Displays an initial comment or review failure without owning load state.
class CommentInitialLoadError extends StatelessWidget {
  const CommentInitialLoadError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 40),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(
                  context,
                  english: 'Try again',
                  arabic: 'إعادة المحاولة',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
