import 'package:flutter/material.dart';

import '../../../../core/services/notification_service.dart';
import '../../../../core/widgets/m3_feedback_pill.dart';
import '../../../../core/utils/localized_text.dart';

/// Displays an initial comment or review failure without owning load state.
class CommentInitialLoadError extends StatelessWidget {
  const CommentInitialLoadError({
    super.key,
    required this.message,
    required this.onRetry,
    this.retryLabel,
  });

  final String message;
  final VoidCallback onRetry;
  final String? retryLabel;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            M3FeedbackPill(
              message: message,
              type: ToastType.error,
              icon: Icons.cloud_off_rounded,
              blurBackdrop: false,
            ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                retryLabel ??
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
