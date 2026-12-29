import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_watching_shelf_cache.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../core/utils/airing_time.dart';
import '../../../../core/utils/catalog_label.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';
import '../home_sections_provider.dart';
import '../view_all_screen.dart';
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
    if (!identical(oldWidget.source, widget.source)) _scheduleRefresh();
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
    if (cache == null || owner == null) return;
    bool current() =>
        mounted &&
        _visible &&
        owner == _owner &&
        identical(cache, _cache) &&
        identical(source, widget.source) &&
        owner ==
            ref.read(animeWitcherAccountServiceProvider).animeLibrarySessionIdentity;
    _running = true;
    final retry = _retry;
    _retry = false;
    try {
      // Start cached dates independently of loading any remaining Watching
      // pages. A cold or slow membership endpoint cannot delay known cards.
      await Future.wait([
        cache.ensureSnapshot(retry: retry, isDemanded: current),
        source
            .refreshUpcomingAiring(cache.cards, isDemanded: current)
            .then((_) {
              if (current()) setState(() {});
            }),
      ]);
      if (current()) {
        await source.refreshUpcomingAiring(cache.cards, isDemanded: current);
      }
    } finally {
      _running = false;
      if (mounted) {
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
      if (mounted && _visible) setState(() {});
    });
  }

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
      _cache?.removeListener(_onShelfChanged);
      _owner = owner;
      _cache = cache?..addListener(_onShelfChanged);
    }
    final becameVisible = visible && !_visible;
    _visible = visible;
    if (visible && (becameVisible || changed)) _scheduleRefresh();
    ref.listen(_upcomingRefreshProvider, (_, _) => _scheduleRefresh(retry: true));

    final watching = cache?.cards ?? const [];
    final items = widget.source.cachedUpcomingAiring(watching);
    final complete = cache?.hasCompleteSnapshot == true &&
        widget.source.hasCompleteUpcomingAiring(watching);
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
    if (items.isEmpty) return const SizedBox.shrink();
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
    _cache?.removeListener(_onShelfChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
