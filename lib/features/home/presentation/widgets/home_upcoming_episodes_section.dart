import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_watching_shelf_cache.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../core/utils/airing_time.dart';
import '../../../../core/utils/catalog_label.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../home_sections_provider.dart';
import '../view_all_screen.dart';
import 'home_poster_rail_layout.dart';
import 'home_section_header.dart';
import 'media_horizontal_list.dart';

final _upcomingRefreshProvider = NotifierProvider<_UpcomingRefresh, int>(
  _UpcomingRefresh.new,
);

class _UpcomingRefresh extends Notifier<int> {
  @override
  int build() => 0;
  void refresh() => state++;
}

void refreshHomeUpcomingEpisodes(WidgetRef ref) =>
    ref.read(_upcomingRefreshProvider.notifier).refresh();

/// The same card and local countdown as Broadcast, scoped to a Watching
/// snapshot. It mounts independently of Home's first catalogue render.
class HomeUpcomingEpisodesSection extends ConsumerStatefulWidget {
  const HomeUpcomingEpisodesSection({
    super.key,
    required this.title,
    required this.source,
    this.fullPage = false,
  });

  final String title;
  final AnimeWitcherNativeProvider source;
  final bool fullPage;

  @override
  ConsumerState<HomeUpcomingEpisodesSection> createState() =>
      _HomeUpcomingEpisodesSectionState();
}

class _HomeUpcomingEpisodesSectionState
    extends ConsumerState<HomeUpcomingEpisodesSection>
    with WidgetsBindingObserver {
  AnimeWitcherWatchingShelfCache? _cache;
  Object? _owner;
  bool _visible = false;
  bool _appVisible = true;
  bool _scheduled = false;
  bool _running = false;
  bool _again = false;
  bool _retry = false;
  bool _finishedAttempt = false;
  int _generation = 0;
  int _automaticRetries = 0;
  Timer? _retryTimer;
  Timer? _expiry;
  DateTime? _expiryFor;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _appVisible = _isVisible(binding.lifecycleState);
    binding.addObserver(this);
  }

  static bool _isVisible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = _isVisible(state);
    if (visible != _appVisible && mounted) {
      setState(() => _appVisible = visible);
    }
  }

  @override
  void didUpdateWidget(HomeUpcomingEpisodesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _resetRequestState();
      _scheduleRefresh();
    }
  }

  void _resetRequestState() {
    ++_generation;
    _running = false;
    _again = false;
    _finishedAttempt = false;
    _automaticRetries = 0;
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _onShelfChanged() {
    if (!mounted) return;
    setState(() {});
    _scheduleRefresh();
  }

  void _scheduleRefresh({bool retry = false}) {
    _retry = _retry || retry;
    if (!_visible) return;
    if (_running) {
      _again = true;
      return;
    }
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && _visible) unawaited(_refresh());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _refresh() async {
    final cache = _cache;
    final owner = _owner;
    final source = widget.source;
    final generation = _generation;
    if (cache == null || owner == null) return;
    bool current() =>
        mounted &&
        _visible &&
        generation == _generation &&
        owner == _owner &&
        identical(cache, _cache) &&
        identical(source, widget.source) &&
        owner ==
            ref.read(animeWitcherAccountServiceProvider).animeLibrarySessionIdentity;
    void publishTiming() {
      if (mounted && (generation != _generation ||
          !identical(source, widget.source) || owner != _owner)) return;
      // This result belongs to the captured session even if the screen was
      // covered during the request. Both the provider scope and membership
      // cache independently reject another account's stale completion.
      final snapshot = source.upcomingAiringSnapshot(owner, cache.cards);
      if (snapshot != null) cache.rememberAiring(owner, snapshot);
      if (current()) setState(() {});
    }

    setState(() => _running = true);
    final retry = _retry;
    _retry = false;
    try {
      // Start cached dates independently of loading any remaining Watching
      // pages. A cold or slow membership endpoint cannot delay known cards.
      await Future.wait([
        cache.ensureSnapshot(retry: retry, isDemanded: current),
        source.refreshUpcomingAiring(
          cache.cards,
          isDemanded: current,
          retry: retry,
          onBatchUpdated: publishTiming,
        ),
      ]);
      if (current()) {
        await source.refreshUpcomingAiring(
          cache.cards,
          isDemanded: current,
          onBatchUpdated: publishTiming,
        );
      }
      publishTiming();
    } finally {
      if (mounted && generation == _generation) {
        _running = false;
        _finishedAttempt = true;
        if (current()) setState(() {});
        if (_again) {
          _again = false;
          _scheduleRefresh();
        }
      }
    }
  }

  /// Cards already have their own lightweight localized label clocks. One
  /// additional local deadline wake removes expired cards, never asserts a
  /// release is playable and does not poll the network each minute.
  void _scheduleExpiry(DateTime? deadline) {
    if (_expiryFor == deadline) return;
    _expiry?.cancel();
    _expiryFor = deadline;
    if (deadline == null) return;
    final delay = deadline.difference(DateTime.now());
    _expiry = Timer(delay.isNegative ? Duration.zero : delay, () {
      _expiryFor = null;
      if (mounted && _visible) {
        setState(() {});
        _scheduleRefresh();
      }
    });
  }

  // Recover once after a transient/partial request without turning the local
  // countdown into a polling loop. A later explicit retry/resume can try again.
  void _scheduleRecovery(bool complete) {
    if (!_visible || complete || !_finishedAttempt || _automaticRetries >= 1) {
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    if (_running || _retryTimer != null) return;
    _retryTimer = Timer(const Duration(minutes: 2), () {
      _retryTimer = null;
      if (!mounted || !_visible) return;
      _automaticRetries++;
      _scheduleRefresh();
    });
  }

  Widget _pending(BuildContext context) {
    final layout = homePosterRailLayout(context, isPortrait: true);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HomeSectionHeader(title: widget.title),
          Semantics(
            label: AppLocalizations.of(context)!.loading,
            excludeSemantics: true,
            child: SizedBox(
              height: layout.listHeight,
              child: ListView.separated(
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.symmetric(
                  horizontal: layout.horizontalPadding,
                ),
                scrollDirection: Axis.horizontal,
                itemCount: 5,
                separatorBuilder: (_, _) => SizedBox(width: layout.spacing),
                itemBuilder: (_, _) => SizedBox(
                  width: layout.cardWidth,
                  child: const AnimePosterShimmer(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _retryRail(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HomeSectionHeader(title: widget.title),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(appText(
              context,
              english: 'Could not load upcoming broadcasts.',
              arabic: 'تعذّر تحميل مواعيد حلقاتك القادمة.',
            )),
            TextButton.icon(
              onPressed: () => _scheduleRefresh(retry: true),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(AppLocalizations.of(context)!.retry),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(animeWitcherAccountServiceProvider);
    // Observe only the account/filter values that affect this shelf. The
    // native provider's filter getter reads its own Ref, so cannot be called
    // inside a Riverpod selector; projection reads it below, during build.
    final (owner, _) = ref.watch(
      accountDataRevisionProvider.select(
        (_) => (
          account.animeLibrarySessionIdentity,
          account.snapshot.profile?.privacySettings.hideEcchiAnime,
        ),
      ),
    );
    final cache = owner == null
        ? null
        : ref.watch(animeWitcherWatchingShelfCacheProvider);
    final visible = owner != null && _appVisible && TickerMode.valuesOf(context).enabled;
    final changed = _owner != owner || !identical(_cache, cache);
    if (changed) {
      _resetRequestState();
      _cache?.removeListener(_onShelfChanged);
      _owner = owner;
      cache?.restoreLocalSnapshot();
      _cache = cache?..addListener(_onShelfChanged);
    }
    if (owner != null && cache != null) {
      widget.source.prepareUpcomingAiringScope(owner, cache.airingRecords);
    }
    final becameVisible = visible && !_visible;
    _visible = visible;
    if (visible && (becameVisible || changed)) _scheduleRefresh();
    ref.listen(_upcomingRefreshProvider, (_, _) => _scheduleRefresh(retry: true));

    final watching = cache?.cards ?? const [];
    final items = widget.source.cachedUpcomingAiring(watching);
    final complete = cache?.hasCompleteSnapshot == true &&
        widget.source.hasCompleteUpcomingAiring(watching);
    _scheduleRecovery(complete);
    final earliest = items.firstOrNull?.nextAiring;
    _scheduleExpiry(visible && earliest != null
        ? airingInstantFromUnixTime(earliest.unixTime)
        : null);
    if (widget.fullPage) {
      return ViewAllScreen(
        title: widget.title,
        initialMediaList: items,
        category: ViewAllCategory.providerContent,
        forcePortrait: true,
        initialHasMore: false,
        cardTiming: MultimediaCardTiming.broadcast,
        emptyMessage: complete
            ? appText(
                context,
                english: 'No future broadcasts in your Watching list.',
                arabic: 'لا توجد مواعيد بث قادمة في قائمة أشاهد الآن.',
              )
            : appText(
                context,
                english: 'Your upcoming broadcasts are not ready yet.',
                arabic: 'لم تجهز مواعيد حلقاتك القادمة بعد.',
              ),
      );
    }
    if (items.isEmpty) {
      if (!visible || complete) return const SizedBox.shrink();
      return !_finishedAttempt || _running
          ? _pending(context)
          : _retryRail(context);
    }
    return MediaHorizontalList(
      showViewAll: complete,
      title: widget.title,
      mediaList: complete ? items.take(12).toList(growable: false) : items,
      heroTagPrefix: 'home_upcoming_episodes',
      flightShelfIdentity: upcomingEpisodesHomeSectionId,
      category: ViewAllCategory.providerContent,
      forcePortrait: true,
      cardTiming: MultimediaCardTiming.broadcast,
      onViewAll: () {
        unawaited(pushOverTaskbar<void>(
          context,
          MaterialPageRoute<void>(
            builder: (_) => HomeUpcomingEpisodesSection(
              title: widget.title,
              source: widget.source,
              fullPage: true,
            ),
          ),
        ));
      },
    );
  }

  @override
  void dispose() {
    _visible = false;
    _expiry?.cancel();
    _retryTimer?.cancel();
    _cache?.removeListener(_onShelfChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
