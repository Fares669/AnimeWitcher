/// V1.4.8 schedule integration: each broadcast day loads independently with
/// bounded pages, pull-to-refresh, request cancellation, and safe tab cleanup.
import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/utils/catalog_label.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/offset_pager.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/catalog_direction.dart';
import '../../../shared/widgets/multimedia_card.dart' show MultimediaCardLayout;
import 'more_catalog_card.dart';
import 'more_catalog_feedback.dart';
import 'more_catalog_grid_layout.dart';

String broadcastScheduleTitle(BuildContext context) =>
    appText(context, english: 'Episode schedule', arabic: 'جدول البث');

String _displayDay(BuildContext context, String day) {
  if (!appUsesEnglish(context)) return day;
  return const <String, String>{
        'السبت': 'Saturday',
        'الأحد': 'Sunday',
        'الإثنين': 'Monday',
        'الثلاثاء': 'Tuesday',
        'الأربعاء': 'Wednesday',
        'الخميس': 'Thursday',
        'الجمعة': 'Friday',
      }[day] ??
      day;
}

class BroadcastScheduleScreen extends ConsumerStatefulWidget {
  const BroadcastScheduleScreen({super.key});

  @override
  ConsumerState<BroadcastScheduleScreen> createState() =>
      _BroadcastScheduleScreenState();
}

class _BroadcastScheduleDayState {
  const _BroadcastScheduleDayState({
    this.items = const <MultimediaItem>[],
    this.nextOffset = 0,
    this.hasMore = true,
    this.loading = false,
    this.loaded = false,
    this.error,
    this.retryRefresh = false,
  });

  final List<MultimediaItem> items;
  final int nextOffset;
  final bool hasMore;
  final bool loading;
  final bool loaded;
  final Object? error;
  final bool retryRefresh;
}

typedef _NativeScheduleInputs = ({
  AnimeWitcherNativeProvider provider,
  ({bool hideEcchi, bool highQualityPosters}) preferences,
});

class _BroadcastScheduleScreenState
    extends ConsumerState<BroadcastScheduleScreen>
    with SingleTickerProviderStateMixin {
  static const int _pageSize = 12;

  late final TabController _tabController;
  late int _selectedDay;
  final _dayStates = {
    for (final day in animeWitcherBroadcastDays)
      day: ValueNotifier(const _BroadcastScheduleDayState()),
  };
  final Map<String, CancelToken> _requestTokens = <String, CancelToken>{};
  _NativeScheduleInputs? _nativeInputsAtLoad;
  bool _hasMixedOrUnknownInputs = false;

  @override
  void initState() {
    super.initState();
    _selectedDay = _todayIndex();
    _tabController = TabController(
      length: animeWitcherBroadcastDays.length,
      vsync: this,
      initialIndex: _selectedDay,
    )..addListener(_handleTabTick);
    unawaited(_loadDay(animeWitcherBroadcastDays[_selectedDay], refresh: true));
  }

  @override
  void dispose() {
    for (final token in _requestTokens.values) {
      token.cancel('Broadcast schedule screen disposed');
    }
    _requestTokens.clear();
    for (final state in _dayStates.values) {
      state.dispose();
    }
    _tabController
      ..removeListener(_handleTabTick)
      ..dispose();
    super.dispose();
  }

  void _handleTabTick() {
    if (_tabController.indexIsChanging) return;
    final value = _tabController.index;
    if (value == _selectedDay) return;
    _selectedDay = value;
    final day = animeWitcherBroadcastDays[value];
    final state = _dayStates[day]!.value;
    if (!state.loaded && !state.loading && state.error == null) {
      unawaited(_loadDay(day, refresh: true));
    }
  }

  int _todayIndex() {
    return switch (DateTime.now().weekday) {
      DateTime.saturday => 0,
      DateTime.sunday => 1,
      DateTime.monday => 2,
      DateTime.tuesday => 3,
      DateTime.wednesday => 4,
      DateTime.thursday => 5,
      DateTime.friday => 6,
      _ => 0,
    };
  }

  AnimeWitcherProvider? _readCatalogProvider() {
    final active = ref.read(activeProviderProvider);
    return active?.supportsBroadcastSchedule == true
        ? active
        : ref.nativeProvider;
  }

  _NativeScheduleInputs? _nativeInputs(AnimeWitcherProvider? provider) {
    // The shipped native implementation has known local inputs. Other
    // implementations or overrides may depend on broader account changes.
    if (provider is! AnimeWitcherNativeProvider ||
        provider.runtimeType != AnimeWitcherNativeProvider) {
      return null;
    }
    return (provider: provider, preferences: provider.broadcastScheduleInputs);
  }

  void _rememberInputs(AnimeWitcherProvider? provider) {
    if (_hasMixedOrUnknownInputs) return;
    final native = _nativeInputs(provider);
    _nativeInputsAtLoad ??= native;
    if (native == null || native != _nativeInputsAtLoad) {
      _hasMixedOrUnknownInputs = true;
    }
  }

  void _onAccountRevision() {
    final native = _nativeInputs(_readCatalogProvider());
    if (!_hasMixedOrUnknownInputs &&
        native != null &&
        native == _nativeInputsAtLoad &&
        !_dayStates.values.any(
          (day) => day.value.loading || day.value.error != null,
        )) {
      // A background sync does not change settled native pages. If a request
      // is running or failed, keep the existing cancellation and retry path.
      return;
    }
    _resetSchedule();
  }

  Future<void> _loadDay(
    String day, {
    required bool refresh,
    bool retry = false,
  }) async {
    final state = _dayStates[day]!;
    final previous = state.value;
    if (refresh && previous.loading && previous.nextOffset == 0) return;
    if (!refresh &&
        (previous.loading ||
            !previous.hasMore ||
            (previous.error != null && !retry))) {
      return;
    }
    final provider = _readCatalogProvider();
    _rememberInputs(provider);
    if (provider == null) {
      if (!mounted) return;
      state.value = _BroadcastScheduleDayState(
        items: previous.items,
        nextOffset: previous.nextOffset,
        hasMore: previous.hasMore,
        loaded: previous.loaded,
        error: StateError('Broadcast schedule provider is unavailable'),
        retryRefresh: refresh,
      );
      return;
    }

    _requestTokens.remove(day)?.cancel('Superseded schedule request');
    final token = CancelToken();
    _requestTokens[day] = token;
    final offset = refresh ? 0 : previous.nextOffset;
    if (mounted) {
      state.value = _BroadcastScheduleDayState(
        items: previous.items,
        nextOffset: offset,
        hasMore: refresh ? true : previous.hasMore,
        loading: true,
        loaded: previous.loaded,
      );
    }

    void recordFailure(Object error) {
      state.value = _BroadcastScheduleDayState(
        items: previous.items,
        nextOffset: previous.nextOffset,
        hasMore: previous.hasMore,
        loaded: previous.loaded,
        error: error,
        retryRefresh: refresh,
      );
    }

    try {
      final page = await provider.getBroadcastSchedulePage(
        day,
        offset: offset,
        limit: _pageSize,
        refresh: refresh,
        cancelToken: token,
      );
      if (!mounted || !identical(_requestTokens[day], token)) return;
      if (page.hasMore && page.nextOffset <= offset) {
        throw StateError('Broadcast schedule cursor did not advance');
      }
      // The map preserves each item's first position and final payload.
      // Feed the two pages directly, without copying a combined input list.
      final deduped = <String, MultimediaItem>{
        if (!refresh)
          for (final item in previous.items) multimediaItemPageKey(item): item,
        for (final item in page.items) multimediaItemPageKey(item): item,
      }.values.toList(growable: false);
      state.value = _BroadcastScheduleDayState(
        items: deduped,
        nextOffset: page.nextOffset,
        hasMore: page.hasMore,
        loaded: true,
      );
    } catch (error) {
      // Only a superseded request should disappear silently. If the current
      // provider cancels independently, leave a working retry, not a spinner.
      if (!mounted || !identical(_requestTokens[day], token)) return;
      recordFailure(error);
    } finally {
      if (identical(_requestTokens[day], token)) {
        _requestTokens.remove(day);
      }
    }
  }

  void _resetSchedule() {
    _nativeInputsAtLoad = null;
    _hasMixedOrUnknownInputs = false;
    for (final token in _requestTokens.values) {
      token.cancel('Broadcast schedule source or preferences changed');
    }
    _requestTokens.clear();
    for (final state in _dayStates.values) {
      state.value = const _BroadcastScheduleDayState();
    }
    unawaited(_loadDay(animeWitcherBroadcastDays[_selectedDay], refresh: true));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(accountDataRevisionProvider, (previous, next) {
      if (previous != next) _onAccountRevision();
    });
    ref.listen(activeProviderProvider, (previous, next) {
      if (!identical(previous, next) &&
          (next?.supportsBroadcastSchedule == true ||
              previous?.supportsBroadcastSchedule == true)) {
        _resetSchedule();
      }
    });

    final colors = Theme.of(context).colorScheme;
    return buildMoreCatalogTabs(
      context,
      title: broadcastScheduleTitle(context),
      // Brand gold is a fill, not a readable foreground on the cream theme.
      selectedTabColor: colors.brightness == Brightness.light
          ? colors.onPrimaryFixedVariant
          : null,
      controller: _tabController,
      tabLabels: animeWitcherBroadcastDays.map(
        (day) => _displayDay(context, day),
      ),
      fitTabLabelHeight: true,
      fitHeaderTitleHeight: true,
      tabChildren: () => [
        for (final day in animeWitcherBroadcastDays)
          // A hidden request may finish while another day is in
          // view. Update only its pane, not the visible grid/cards.
          ValueListenableBuilder<_BroadcastScheduleDayState>(
            valueListenable: _dayStates[day]!,
            builder: (context, state, _) => _ScheduleDayBody(
              day: day,
              state: state,
              onRefresh: () => _loadDay(day, refresh: true),
              onLoadMore: () => _loadDay(day, refresh: false),
              onRetryAppend: () => _loadDay(day, refresh: false, retry: true),
            ),
          ),
      ],
    );
  }
}

class _ScheduleDayBody extends StatelessWidget {
  const _ScheduleDayBody({
    required this.day,
    required this.state,
    required this.onRefresh,
    required this.onLoadMore,
    required this.onRetryAppend,
  });

  final String day;
  final _BroadcastScheduleDayState state;

  final Future<void> Function() onRefresh;
  final Future<void> Function() onLoadMore;
  final Future<void> Function() onRetryAppend;

  @override
  Widget build(BuildContext context) {
    if ((state.loading || !state.loaded) &&
        state.items.isEmpty &&
        state.error == null) {
      final grid = _broadcastGridLayout(context);
      return Semantics(
        container: true,
        liveRegion: true,
        excludeSemantics: true,
        label: appText(
          context,
          english: 'Loading the schedule for ${_displayDay(context, day)}',
          arabic: 'جارٍ تحميل جدول البث ليوم $day',
        ),
        child: AnimeCatalogShimmer(
          padding: grid.padding,
          gridDelegate: grid.delegate,
        ),
      );
    }
    if (state.error != null && state.items.isEmpty) {
      return CatalogFirstPageError(
        message: appText(
          context,
          english: 'Could not load the schedule.',
          arabic: 'تعذر تحميل جدول البث',
        ),
        onRetry: state.retryRefresh ? onRefresh : onRetryAppend,
      );
    }
    if (state.items.isEmpty) {
      return MouseDragRefreshIndicator(
        onRefresh: onRefresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.symmetric(horizontal: 24),
                child: Center(
                  child: state.hasMore
                      ? TextButton.icon(
                          onPressed: onLoadMore,
                          icon: const Icon(Icons.expand_more_rounded),
                          label: Text(
                            appText(
                              context,
                              english: 'Load more',
                              arabic: 'تحميل المزيد',
                            ),
                            textAlign: TextAlign.center,
                          ),
                        )
                      : Text(
                          appText(
                            context,
                            english: 'Nothing is scheduled for this day.',
                            arabic: 'لا يوجد بث مجدول لهذا اليوم',
                          ),
                          textAlign: TextAlign.center,
                        ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: MouseDragRefreshIndicator(
            onRefresh: onRefresh,
            child: _ScheduleGrid(
              items: state.items,
              day: day,
              // Refresh retains old rows but restarts at cursor zero. Its
              // pull-to-refresh feedback is separate from pending append.
              isLoadingMore: state.loading && state.nextOffset > 0,
              hasMore: !state.loading && state.hasMore && state.error == null,
              onLoadMore: onLoadMore,
            ),
          ),
        ),
        if (state.error != null)
          CatalogRecoveryNotice(
            message: state.retryRefresh
                ? appText(
                    context,
                    english: 'Could not refresh the schedule. Showing previous results.',
                    arabic: 'تعذر تحديث الجدول، يتم عرض النتائج السابقة',
                  )
                : appText(
                    context,
                    english: 'Could not load more of the schedule.',
                    arabic: 'تعذر تحميل المزيد من الجدول',
                  ),
            onRetry: state.retryRefresh ? onRefresh : onRetryAppend,
          ),
      ],
    );
  }
}

({EdgeInsets padding, SliverGridDelegate delegate}) _broadcastGridLayout(
  BuildContext context,
) {
  final grid = moreCatalogGridLayout(context);
  final delegate = grid.delegate;
  final countdownSize = MediaQuery.textScalerOf(context)
      .scale(MultimediaCardLayout.airingBadgeFontSize);
  if (countdownSize < MultimediaCardLayout.largeAiringBadgeFontSize ||
      delegate is! SliverGridDelegateWithFixedCrossAxisCount ||
      delegate.crossAxisCount != 3) {
    return grid;
  }
  // Keep the ordinary gallery density. At accessibility sizes the live
  // countdown needs room for a word, not three narrow ellipsized tiles.
  // This depends only on the viewport, never on a card's ticking deadline.
  final usableWidth =
      MediaQuery.sizeOf(context).width - grid.padding.horizontal;
  final minimumWidth = 26 + 3.8 * countdownSize; // Badge margins + scaled ink.
  final columns =
      ((usableWidth + delegate.crossAxisSpacing) /
              (minimumWidth + delegate.crossAxisSpacing))
          .floor()
          .clamp(1, delegate.crossAxisCount)
          .toInt();
  if (columns == delegate.crossAxisCount) return grid;
  return (
    padding: grid.padding,
    delegate: SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: delegate.crossAxisSpacing,
      mainAxisSpacing: delegate.mainAxisSpacing,
      childAspectRatio: delegate.childAspectRatio,
    ),
  );
}

class _ScheduleGrid extends StatelessWidget {
  const _ScheduleGrid({
    required this.items,
    required this.day,
    required this.isLoadingMore,
    required this.hasMore,
    required this.onLoadMore,
  });

  final List<MultimediaItem> items;
  final String day;
  final bool isLoadingMore;
  final bool hasMore;
  final Future<void> Function() onLoadMore;

  @override
  Widget build(BuildContext context) {
    final grid = _broadcastGridLayout(context);
    final tailCount = isLoadingMore
        ? AnimeCatalogShimmer.loadMoreCount
        : (hasMore ? 1 : 0);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification &&
            notification.depth == 0 &&
            notification.metrics.pixels >
                notification.metrics.minScrollExtent &&
            notification.metrics.maxScrollExtent >
                notification.metrics.minScrollExtent &&
            (notification.scrollDelta ?? 0) > 0 &&
            hasMore &&
            !isLoadingMore &&
            notification.metrics.extentAfter < 360) {
          unawaited(onLoadMore());
        }
        return false;
      },
      child: CatalogDirection(
        child: GridView.builder(
          key: PageStorageKey<String>('broadcast-$day'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: grid.padding,
          gridDelegate: grid.delegate,
          // MoreCatalogCard already paints its image and labels in a boundary.
          addRepaintBoundaries: false,
          itemCount: items.length + tailCount,
          itemBuilder: (context, index) {
            if (index >= items.length) {
              if (isLoadingMore) {
                const poster = RepaintBoundary(child: AnimePosterShimmer());
                return index == items.length
                    ? Semantics(
                        container: true,
                        liveRegion: true,
                        excludeSemantics: true,
                        label: appText(
                          context,
                          english: 'Loading more broadcasts',
                          arabic: 'جارٍ تحميل المزيد من جدول البث',
                        ),
                        child: poster,
                      )
                    : const ExcludeSemantics(child: poster);
              }
              return RepaintBoundary(
                child: Center(
                  child: IconButton(
                    tooltip: appText(
                      context,
                      english: 'Load more',
                      arabic: 'تحميل المزيد',
                    ),
                    onPressed: onLoadMore,
                    icon: const Icon(Icons.expand_more_rounded),
                  ),
                ),
              );
            }
            final item = items[index];
            return MoreCatalogCard(
              key: ValueKey((day, multimediaItemPageKey(item))),
              scope: 'broadcast-$day',
              item: item,
              index: index,
              timing: MultimediaCardTiming.broadcast,
            );
          },
        ),
      ),
    );
  }
}
