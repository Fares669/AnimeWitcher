import 'dart:math' as math;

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

import 'resume_history_owner.dart';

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
  bool _saving = false;

  static Object _identity(HistoryItem history) {
    final work = history.item;
    return (work.provider, work.contentType, work.url);
  }

  @override
  void didUpdateWidget(covariant ContinueWatchingSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_scrollController.hasClients ||
        _scrollController.offset <= 0 ||
        oldWidget.items.isEmpty ||
        widget.items.isEmpty ||
        _identity(oldWidget.items.first) == _identity(widget.items.first)) {
      return;
    }
    // A replacement history should begin at the newest entry, not inherit
    // an unrelated scroll position. Ordinary removals and updates stay put.
    final previous = oldWidget.items.map(_identity).toSet();
    if (widget.items.any((entry) => previous.contains(_identity(entry)))) {
      return;
    }
    final feed = widget.items;
    final priorOffset = _scrollController.offset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          identical(widget.items, feed) &&
          _scrollController.hasClients &&
          _scrollController.offset == priorOffset) {
        _scrollController.jumpTo(0);
      }
    });
  }

  Future<void> _clearContinueWatching() async {
    if (_clearing) return;
    final l10n = AppLocalizations.of(context)!;
    final route = ModalRoute.of(context);
    final source = ref.read(activeProviderProvider)?.packageName;
    final owner = ResumeHistoryOwner(ref);
    final works = widget.items.map(_identity).toSet();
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
      if (!confirmed || !mounted || !owner.current) return;
      final notifications = ref.read(notificationServiceProvider);
      // The clear command acts on all current works. An intervening history
      // sync may have added entries that weren't included in this approval.
      if (widget.items.any((entry) => !works.contains(_identity(entry)))) {
        if (route?.isCurrent ?? true) {
          notifications.showError(
            'تغيّرت قائمة مواصلة المشاهدة. راجعها ثم أعد المحاولة.',
          );
        }
        return;
      }
      setState(() => _saving = true);
      final notifier = ref.read(continueWatchingProvider.notifier);
      try {
        await notifier.clearAllFor(source);
        if (mounted && owner.current && (route?.isCurrent ?? true)) {
          notifications.showSuccess('تم مسح قائمة مواصلة المشاهدة');
        }
      } catch (_) {
        if (mounted && owner.current && (route?.isCurrent ?? true)) {
          notifications.showError(
            'تعذّر مسح قائمة مواصلة المشاهدة. حاول مجددًا.',
          );
        }
      }
    } finally {
      owner.close();
      if (mounted) {
        setState(() {
          _clearing = false;
          _saving = false;
        });
      }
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

    final preferredWidth = isLarge ? 360.0 : 280.0;
    final scaler = MediaQuery.textScalerOf(context);
    // Reserve room for the series, episode and subtitle, including Readex
    // Pro's Arabic line metrics and a clear margin above the progress bar.
    final listHeight = math.max(
      isLarge ? 200.0 : 150.0,
      (2 * scaler.scale(12) + scaler.scale(14)) * 1.6 + 46,
    );
    final clear = AppLocalizations.of(context)!.clearAll;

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
              icon: Icon(
                _saving ? Icons.hourglass_top_rounded : Icons.delete_outline,
                size: 16,
              ),
              label: Semantics(
                liveRegion: _saving,
                child: Text(
                  _saving ? 'جارٍ المسح…' : clear,
                  semanticsLabel: _saving
                      ? 'جارٍ مسح قائمة ${widget.title}'
                      : '$clear، ${widget.title}',
                ),
              ),
            ),
          ),
          SizedBox(
            height: listHeight,
            child: LayoutBuilder(
              builder: (context, bounds) {
                final inset = isLarge
                    ? LayoutConstants.dashboardContentPadding
                    : 16.0;
                const spacing = 16.0;
                final width = (bounds.maxWidth - inset * 2)
                    .clamp(0.0, preferredWidth)
                    .toDouble();
                final stride = width + spacing;
                return DesktopScrollWrapper(
                  controller: _scrollController,
                  showButtons: isLarge, // Show nav buttons on desktop and TV
                  // Stride-aligned (one card per click) so the rail's snap
                  // logic doesn't re-animate after a button click.
                  scrollAmount: stride,
                  child: PagedRail(
                    controller: _scrollController,
                    itemExtent: stride,
                    cacheExtent: isLarge ? 1200 : stride * 2,
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    // Each RTL card already includes a trailing gap.
                    padding: EdgeInsets.only(
                      right: inset,
                      left: math.max(0.0, inset - spacing),
                      top: 8,
                      bottom: 8,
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
                          key: ValueKey(_identity(historyItem)),
                          historyItem: historyItem,
                          width: width,
                          isLarge: isLarge,
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
