import 'package:flutter/material.dart';

import '../../core/utils/localized_text.dart';

/// Recoverable full-page state for catalogue requests. A failed request alone
/// cannot distinguish an unavailable source from an offline device.
class RecoverableNetworkState extends StatefulWidget {
  const RecoverableNetworkState({
    super.key,
    required this.onRetry,
    this.onOpenDownloads,
    this.isOffline = false,
  });

  final Future<void> Function() onRetry;
  final VoidCallback? onOpenDownloads;

  /// Use only when the caller has an explicit offline state.
  final bool isOffline;

  @override
  State<RecoverableNetworkState> createState() =>
      _RecoverableNetworkStateState();
}

class _RecoverableNetworkStateState extends State<RecoverableNetworkState>
    with NetworkRetryState<RecoverableNetworkState> {
  @override
  Future<void> Function() get onRetry => widget.onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final openDownloads = widget.onOpenDownloads;
    final offline = widget.isOffline;
    final title = offline
        ? appText(
            context,
            english: 'No internet connection',
            arabic: 'تعذر الاتصال بالإنترنت',
          )
        : appText(
            context,
            english: 'Couldn’t load content',
            arabic: 'تعذّر تحميل المحتوى',
          );
    final message = offline
        ? appText(
            context,
            english: 'Check your connection, then try again.',
            arabic: 'تحقق من اتصالك ثم أعد المحاولة.',
          )
        : openDownloads == null
        ? appText(
            context,
            english: 'Try again in a moment.',
            arabic: 'أعد المحاولة بعد قليل.',
          )
        : appText(
            context,
            english:
                'Try again or open Downloads to continue with what you saved.',
            arabic: 'أعد المحاولة أو افتح التنزيلات لمتابعة ما حفظته.',
          );

    return RefreshIndicator.adaptive(
      onRefresh: retry,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              // Padding lives inside the viewport-height box, not in addition
              // to it. Short pages still allow pull-to-refresh via physics.
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerHigh,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Icon(
                              offline
                                  ? Icons.wifi_off_rounded
                                  : Icons.sync_problem_rounded,
                              size: 32,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Semantics(
                          header: true,
                          liveRegion: true,
                          child: Text(
                            title,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            buildRetryButton(context),
                            if (openDownloads != null)
                              OutlinedButton.icon(
                                onPressed: openDownloads,
                                icon: const Icon(
                                  Icons.download_for_offline_rounded,
                                ),
                                label: Text(
                                  appText(
                                    context,
                                    english: 'Downloads',
                                    arabic: 'التنزيلات',
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Shares the in-flight retry guard between the button and any refresh gesture.
mixin NetworkRetryState<T extends StatefulWidget> on State<T> {
  bool _isRetrying = false;

  Future<void> Function() get onRetry;

  Future<void> retry() async {
    if (_isRetrying) return;
    setState(() => _isRetrying = true);
    try {
      await onRetry();
    } finally {
      if (mounted) setState(() => _isRetrying = false);
    }
  }

  Widget buildRetryButton(BuildContext context) {
    return FilledButton.icon(
      onPressed: _isRetrying ? null : retry,
      icon: _isRetrying
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh_rounded),
      label: Text(appText(context, english: 'Retry', arabic: 'إعادة المحاولة')),
    );
  }
}
