import 'package:flutter/material.dart';

import '../../../core/services/notification_service.dart';
import '../../../core/widgets/m3_feedback_pill.dart';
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
                  child: M3FeedbackPill(
                    message: message,
                    type: ToastType.error,
                    icon: Icons.cloud_off_rounded,
                    blurBackdrop: false,
                  ),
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
            Semantics(
              liveRegion: true,
              child: M3FeedbackPill(
                message: message,
                type: ToastType.error,
                icon: Icons.cloud_off_rounded,
                blurBackdrop: false,
              ),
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

IconData _catalogPagingGlyph(bool retry) =>
    retry ? Icons.refresh_rounded : Icons.expand_more_rounded;

String _catalogPagingLabel(BuildContext context, bool retry) => appText(
  context,
  english: retry ? 'Try again' : 'Load more',
  arabic: retry ? 'إعادة المحاولة' : 'تحميل المزيد',
);

/// The paging action when an empty page or a grid cell has room for a label.
TextButton buildCatalogPagingTextButton(
  BuildContext context,
  VoidCallback onPressed, {
  bool retry = false,
}) => TextButton.icon(
  onPressed: onPressed,
  icon: Icon(_catalogPagingGlyph(retry)),
  label: Text(_catalogPagingLabel(context, retry), textAlign: TextAlign.center),
);

/// An icon-only paging cell. A section can add context to its spoken label.
IconButton buildCatalogPagingIconButton(
  BuildContext context,
  VoidCallback onPressed, {
  bool retry = false,
  String Function(String label)? semanticLabel,
}) {
  final label = _catalogPagingLabel(context, retry);
  return IconButton(
    tooltip: label,
    onPressed: onPressed,
    icon: Icon(
      _catalogPagingGlyph(retry),
      semanticLabel: semanticLabel?.call(label),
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
        ? buildCatalogPagingTextButton(context, onLoadMore)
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
