import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/core/utils/responsive_breakpoints.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';

import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/shared/widgets/confirm_dialog.dart';
import 'package:animewitcher/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/notification_service.dart';

class ContinueWatchingSection extends ConsumerStatefulWidget {
  final String title;
  final List<HistoryItem> items;
  final double? topPadding;

  const ContinueWatchingSection({
    super.key,
    required this.title,
    required this.items,
    this.topPadding,
  });

  @override
  ConsumerState<ContinueWatchingSection> createState() =>
      _ContinueWatchingSectionState();
}

class _ContinueWatchingSectionState
    extends ConsumerState<ContinueWatchingSection> {
  final ScrollController _scrollController = ScrollController();
  bool _clearing = false;

  Future<void> _clearContinueWatching() async {
    if (_clearing) return;
    final l10n = AppLocalizations.of(context)!;
    final route = ModalRoute.of(context);
    final source = ref.read(activeProviderProvider)?.packageName;
    setState(() => _clearing = true);
    try {
      final confirmed = await showConfirmDialog(
        context,
        title: 'مسح قائمة مواصلة المشاهدة',
        subject: l10n.continueWatching,
        message: 'ستُزال عناصر هذه القائمة فقط. آخر المشاهدات تبقى محفوظة.',
        confirmLabel: l10n.clearAll,
        cancelLabel: l10n.cancel,
      );
      if (!confirmed || !mounted) return;
      final notifier = ref.read(continueWatchingProvider.notifier);
      final notifications = ref.read(notificationServiceProvider);
      try {
        await notifier.clearAllFor(source);
        if (route?.isCurrent ?? mounted) {
          notifications.showSuccess('تم مسح قائمة مواصلة المشاهدة');
        }
      } catch (_) {
        if (route?.isCurrent ?? mounted) {
          notifications.showError(
            'تعذّر مسح قائمة مواصلة المشاهدة. حاول مجددًا.',
          );
        }
      }
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();

    final isLarge = context.isTabletOrLarger;

    final double width = isLarge ? 360.0 : 280.0;
    final double listHeight = isLarge ? 200.0 : 150.0;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HomeSectionHeader(
            title: widget.title,
            topPadding: widget.topPadding ?? 24,
            bottomPadding: 12,
            action: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
                minimumSize: const Size(48, 48),
              ),
              onPressed: _clearing ? null : _clearContinueWatching,
              icon: const Icon(Icons.delete_outline, size: 16),
              label: Text(AppLocalizations.of(context)!.clearAll),
            ),
          ),
          SizedBox(
            height: listHeight,
            child: DesktopScrollWrapper(
              controller: _scrollController,
              showButtons: isLarge, // Show nav buttons on desktop and TV
              // Stride-aligned (one card per click) so the rail's snap
              // logic doesn't re-animate after a button click.
              scrollAmount: width + 16,
              child: Builder(
                builder: (context) {
                  const double spacing = 16.0;
                  return PagedRail(
                    controller: _scrollController,
                    itemExtent: width + spacing,
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    padding: EdgeInsets.symmetric(
                      horizontal: isLarge
                          ? LayoutConstants.dashboardContentPadding
                          : 16,
                      vertical: 8,
                    ),
                    itemCount: widget.items.length,
                    itemBuilder: (context, index) {
                      final historyItem = widget.items[index];
                      // itemExtent hands children TIGHT width constraints, so
                      // the SizedBox(width:) would be overridden and the card
                      // would stretch across the whole stride (losing the
                      // 16px gap). Padding deflates the constraints instead.
                      return Padding(
                        padding: const EdgeInsetsDirectional.only(end: spacing),
                        child: ContinueWatchingCard(
                          key: ValueKey(historyItem.item.url),
                          historyItem: historyItem,
                          width: width,
                          isLarge: isLarge,
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
