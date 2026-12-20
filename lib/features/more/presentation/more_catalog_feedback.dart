import 'package:flutter/material.dart';

import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/mouse_drag_refresh_indicator.dart';

/// Keep the recovery action inside short panes and system gesture insets.
/// Do not scroll the entire page away when only the message needs more room.
class CatalogRecoveryNotice extends StatelessWidget {
  const CatalogRecoveryNotice({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .32,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(message, textAlign: TextAlign.center),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: appText(
                  context,
                  english: 'Try again',
                  arabic: 'إعادة المحاولة',
                ),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The shared catalogue error uses a non-scrollable column. The schedule and
/// upcoming views can also be opened in short nested panes.
class CatalogFirstPageError extends StatelessWidget {
  const CatalogFirstPageError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 42),
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(message, textAlign: TextAlign.center),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(
                  context,
                  english: 'Try again',
                  arabic: 'إعادة المحاولة',
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Keep a successful empty catalog refreshable, with continuation only when
/// the caller has another page.
Widget buildRefreshableCatalogEmpty(
  BuildContext context, {
  required RefreshCallback onRefresh,
  required String englishMessage,
  required String arabicMessage,
  VoidCallback? onLoadMore,
  EdgeInsets? safeAreaMinimum,
}) {
  final content = Center(
    child: onLoadMore != null
        ? TextButton.icon(
            onPressed: onLoadMore,
            icon: const Icon(Icons.expand_more_rounded),
            label: Text(
              appText(context, english: 'Load more', arabic: 'تحميل المزيد'),
              textAlign: TextAlign.center,
            ),
          )
        : Text(
            appText(context, english: englishMessage, arabic: arabicMessage),
            textAlign: TextAlign.center,
          ),
  );
  return MouseDragRefreshIndicator(
    onRefresh: onRefresh,
    child: CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: safeAreaMinimum == null
              ? content
              : SafeArea(top: false, minimum: safeAreaMinimum, child: content),
        ),
      ],
    ),
  );
}
