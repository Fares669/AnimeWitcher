import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/storage/storage_service.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/domain/entity/manga.dart';
import '../../../core/extensions/base_provider.dart';

import '../../settings/presentation/general_settings_provider.dart';
import 'home_rail_cache.dart';
import 'home_section_preferences.dart';
import 'home_sections_provider.dart';
import 'home_state.dart';

part 'home_provider.g.dart';

@Riverpod(keepAlive: true)
class HomeData extends _$HomeData {
  int _fetchGeneration = 0;
  int _lastPreservedFailureGeneration = -1;
  String? _sourceScope;
  String? _mangaScope;
  // Account restoration can emit several revisions without changing the
  // public Home feed. This window is shorter than the regular account sync
  // cadence so it doesn't turn off the occasional background refresh.
  static const _accountRevisionCoalescingWindow = Duration(seconds: 30);
  final _nativeLoadAge = Stopwatch();
  (AnimeWitcherNativeProvider, AnimeWitcherProvider?, bool)? _nativeDemand;

  AnimeWitcherProvider? _readMangaProvider() {
    // A separate Manga tab has its own load and warm-up. Home never paints
    // these rows in that layout, so don't fetch or hold its redundant copy.
    final original = originalHomeSource(ref.read(activeProviderProvider));
    if (original != null) return original;
    if (ref.read(mangaHasOwnTabProvider)) return null;
    AnimeWitcherProvider? firstManga;
    for (final provider in ref.read(extensionManagerProvider)) {
      if (!provider.supportedTypes.contains(ProviderType.manga)) continue;
      if (provider.packageName == animeWitcherNativeProviderId) return provider;
      firstManga ??= provider;
    }
    return firstManga;
  }

  (AnimeWitcherNativeProvider, AnimeWitcherProvider?, bool)? _demandFor(
    AnimeWitcherProvider? anime,
    AnimeWitcherProvider? manga,
  ) {
    // Only the built-in public catalogue has these account dependencies.
    // Other providers keep their existing refresh behavior.
    if (anime is! AnimeWitcherNativeProvider ||
        (manga != null && manga is! AnimeWitcherNativeProvider)) {
      return null;
    }
    return (anime, manga, anime.hidesEcchiInDiscovery);
  }

  @override
  HomeState build() {
    // Account sync (including the 1-minute foreground refresh) must not
    // tear down a loaded home page. Refetch in the background instead.
    ref.listen<int>(accountDataRevisionProvider, (previous, next) {
      if (previous == next) return;
      final active = ref.read(activeProviderProvider);
      if (active == null) return;
      final manga = _readMangaProvider();
      if (_nativeDemand != null &&
          _nativeLoadAge.elapsed < _accountRevisionCoalescingWindow &&
          _nativeDemand == _demandFor(active, manga)) {
        // Account-owned rows, e.g. Continue Watching, observe the revision
        // independently. Don't restart an equivalent public catalogue load.
        return;
      }
      unawaited(_fetch(active, manga, keepCurrent: true));
    });

    ref.listen<AnimeWitcherProvider?>(activeProviderProvider, (previous, next) {
      if (identical(previous, next)) return;
      if (next == null) {
        ++_fetchGeneration;
        _nativeDemand = null;
        _sourceScope = null;
        _mangaScope = null;
        state = const HomeNoProvider();
        return;
      }
      unawaited(fetch());
    });

    ref.listen(homeSectionPreferencesProvider, (previous, next) {
      if (previous != null &&
          originalHomeSource(ref.read(activeProviderProvider)) != null &&
          previous.hidden.any((id) => !next.isHidden(id))) {
        unawaited(fetch(keepCurrent: true));
      }
    });

    // HomeData outlives the route. Observe this one layout setting even
    // while Home itself has no active widget subscription (e.g. Settings is
    // open). A paused provider listener can otherwise miss the moment when
    // the separate Manga tab disappears and Home needs the chapter rail.
    final mangaTabSubscription = ref.container.listen<bool>(
      mangaHasOwnTabProvider,
      (previous, ownTab) {
        if (!ref.mounted || previous == ownTab ||
            originalHomeSource(ref.read(activeProviderProvider)) != null) {
          return;
        }
        if (ownTab) {
          _mangaScope = null;
          final current = state;
          if (current is HomeSuccess && current.latestManga.isNotEmpty) {
            state = HomeSuccess(current.data, news: current.news);
          }
        } else {
          // Read the settled setting rather than selecting a Manga source
          // inside the notification that is changing that setting.
          scheduleMicrotask(() {
            if (!ref.mounted || ref.read(mangaHasOwnTabProvider) ||
                ref.read(activeProviderProvider) == null) {
              return;
            }
            unawaited(fetch(keepCurrent: true));
          });
        }
      },
    );
    ref.onDispose(mangaTabSubscription.close);

    final activeProvider = ref.read(activeProviderProvider);
    if (activeProvider == null) {
      return const HomeNoProvider();
    }

    final manga = _readMangaProvider();
    final scope = _sourceScope = homeRailScope(activeProvider);
    final mangaScope = _mangaScope = _mangaScopeFor(activeProvider, manga);
    final generation = _fetchGeneration;
    scheduleMicrotask(() {
      if (ref.mounted && generation == _fetchGeneration) {
        unawaited(_fetch(activeProvider, manga, keepCurrent: true));
      }
    });
    return _restore(scope, mangaScope) ?? const HomeLoading();
  }

  static String _snapshotKey(String scope) => 'home_snapshot_$scope';
  static String _newsKey(String scope) => 'home_news_snapshot_v1:$scope';
  static String _chaptersKey(String scope) => 'home_chapters_snapshot_v1:$scope';

  bool _showsManga(AnimeWitcherProvider activeProvider) =>
      originalHomeSource(activeProvider) == null
      ? !ref.read(mangaHasOwnTabProvider)
      : !ref.read(homeSectionPreferencesProvider).isHidden('manga_recent');

  String? _mangaScopeFor(
    AnimeWitcherProvider activeProvider,
    AnimeWitcherProvider? manga,
  ) => manga == null || !_showsManga(activeProvider)
      ? null
      : homeRailScope(manga);

  HomeSuccess? _restore(String scope, String? mangaScope) {
    final cache = ref.read(homeRailCacheProvider);
    final data = cache.read(_snapshotKey(scope), (decoded) {
      final rows = decoded is Map ? decoded['rows'] : null;
      if (rows is! Map) return null;
      return <String, List<MultimediaItem>>{
        for (final entry in rows.entries)
          if (entry.key is String && entry.value is List)
            (entry.key as String): readHomeCards(entry.value),
      };
    }) ?? const <String, List<MultimediaItem>>{};
    final news = cache.read(_newsKey(scope), _readNews) ?? const <NewsItem>[];
    final manga = _restoreManga(cache, mangaScope);
    return _hasCards(data, news, manga)
        ? HomeSuccess(data, news: news, latestManga: manga)
        : null;
  }

  static List<MangaLatestChapter> _restoreManga(HomeRailCache cache, String? scope) =>
      scope == null
      ? const []
      : cache.read(_chaptersKey(scope), _readChapters) ?? const [];

  static List<NewsItem>? _readNews(Object? decoded) {
    if (decoded is! List) return null;
    return [
      for (final row in decoded)
        if (row is Map && row['id'] is String && row['title'] is String &&
            row['imageUrl'] is String)
          NewsItem(
            id: row['id'] as String,
            title: row['title'] as String,
            imageUrl: row['imageUrl'] as String,
            newsUrl: row['newsUrl'] as String?,
            animeId: row['animeId'] as String?,
            docRef: row['docRef'] as String?,
            publishedAt: DateTime.tryParse(row['publishedAt'] as String? ?? ''),
          ),
    ];
  }

  static List<MangaLatestChapter>? _readChapters(Object? decoded) {
    if (decoded is! List) return null;
    final chapters = <MangaLatestChapter>[];
    for (final row in decoded) {
      if (row is! Map || row['manga'] is! Map<String, dynamic>) continue;
      final chapter = MangaChapter.fromJson(row['chapter']);
      if (chapter == null) continue;
      chapters.add(MangaLatestChapter(
        manga: MultimediaItem.fromJson(row['manga'] as Map<String, dynamic>),
        chapter: chapter,
      ));
    }
    return chapters;
  }

  static bool _hasCards(
    Map<String, List<MultimediaItem>> data,
    List<NewsItem> news,
    List<MangaLatestChapter> manga,
  ) => news.isNotEmpty || manga.isNotEmpty || data.values.any((row) => row.isNotEmpty);

  static Map<String, List<MultimediaItem>> _applyMedia(
    Map<String, List<MultimediaItem>> incoming,
    Map<String, List<MultimediaItem>> previous,
  ) {
    if (incoming is! ProviderHomeFeed) return incoming;
    return {
      for (final entry in incoming.entries)
        entry.key: incoming.failedRows.contains(entry.key)
            ? previous[entry.key] ?? entry.value
            : entry.value,
      for (final name in {...incoming.failedRows, ...incoming.skippedRows})
        if (!incoming.containsKey(name))
          if (previous[name] case final kept?) name: kept,
    };
  }

  /// Retry after an offline/error screen. Do not reconnect the shared native
  /// catalogue pool: healthy requests from other screens may still use it.
  Future<void> retry() async {
    final provider = ref.read(activeProviderProvider);
    if (provider is AnimeWitcherNativeProvider) {
      provider.prepareForHomeNetworkRetry();
    } else {
      provider?.prepareForNetworkRetry();
    }
    await fetch();
  }

  /// A user-initiated refresh keeps the usable page, but reports a failure
  /// from its own still-current request so the UI can offer an actionable retry.
  Future<void> refreshVisible() async {
    final generation = _fetchGeneration + 1;
    await fetch(keepCurrent: true);
    if (ref.mounted &&
        generation == _fetchGeneration &&
        generation == _lastPreservedFailureGeneration) {
      throw StateError('Could not refresh the visible Home catalogue.');
    }
  }

  /// Loads Home without clearing usable rows from the same source/policy.
  /// [keepCurrent] also keeps a settled empty result during normal refreshes.
  Future<void> fetch({bool keepCurrent = false}) async {
    final active = ref.read(activeProviderProvider);
    return _fetch(
      active,
      active == null ? null : _readMangaProvider(),
      keepCurrent: keepCurrent,
    );
  }

  Future<void> _fetch(
    AnimeWitcherProvider? activeProvider,
    AnimeWitcherProvider? mangaProvider, {
    required bool keepCurrent,
  }) async {
    final generation = ++_fetchGeneration;
    _nativeDemand = _demandFor(activeProvider, mangaProvider);
    if (activeProvider == null) {
      _sourceScope = null;
      _mangaScope = null;
      state = const HomeNoProvider();
      return;
    }

    final scope = homeRailScope(activeProvider);
    final mangaScope = _mangaScopeFor(activeProvider, mangaProvider);
    final cache = ref.read(homeRailCacheProvider);
    final oldState = state;
    final matching = _sourceScope == scope && oldState is HomeSuccess
        ? oldState
        : null;
    final previous = matching == null
        ? _restore(scope, mangaScope)
        : _mangaScope == mangaScope
        ? matching
        : HomeSuccess(
            matching.data,
            news: matching.news,
            latestManga: _restoreManga(cache, mangaScope),
          );
    _sourceScope = scope;
    _mangaScope = mangaScope;
    final usable = previous != null &&
        (keepCurrent || _hasCards(previous.data, previous.news, previous.latestManga));
    if (!usable) {
      if (oldState is! HomeLoading) state = const HomeLoading();
    } else if (!identical(previous, oldState)) {
      state = previous!;
    }

    if (_nativeDemand != null) {
      _nativeLoadAge
        ..reset()
        ..start();
    }

    final original = originalHomeSource(activeProvider);
    final preferences = original == null ? null : ref.read(homeSectionPreferencesProvider);
    bool current() => ref.mounted && generation == _fetchGeneration;
    bool showsNews() => original == null || !ref.read(homeSectionPreferencesProvider).isHidden('news');

    // Paint known cached rails during refresh, but keep the historical cold
    // catalogue gate when there is no snapshot yet. Side data that lands
    // first joins the initial catalogue result instead of displacing its
    // loading surface; it still has independent persistence for future boots.
    List<NewsItem>? retrievedNews;
    List<MangaLatestChapter>? retrievedManga;
    if (showsNews()) {
      unawaited(
        _orNull(() => activeProvider.getHomeNewsPage(limit: 10)).then((page) {
          if (page == null || !current() || !showsNews()) return;
          final news = List<NewsItem>.unmodifiable(page.items.take(10));
          cache.write(_newsKey(scope), news.isEmpty ? null : [
            for (final item in news) {
              'id': item.id,
              'title': item.title,
              'imageUrl': item.imageUrl,
              'newsUrl': item.newsUrl,
              'animeId': item.animeId,
              'docRef': item.docRef,
              'publishedAt': item.publishedAt?.toIso8601String(),
            },
          ]);
          retrievedNews = news;
          final shown = state;
          if (shown is! HomeSuccess ||
              (news.isEmpty && shown.news.isEmpty)) return;
          state = HomeSuccess(
            shown.data,
            news: news,
            latestManga: shown.latestManga,
          );
        }),
      );
    }
    if (mangaProvider != null && mangaScope != null) {
      unawaited(
        _orNull(() => mangaProvider.getLatestMangaPage(limit: 20)).then((page) {
          if (page == null || !current() || !_showsManga(activeProvider)) return;
          final manga = List<MangaLatestChapter>.unmodifiable(page.items.take(20));
          cache.write(_chaptersKey(mangaScope), manga.isEmpty ? null : [
            for (final item in manga) {'manga': item.manga, 'chapter': item.chapter},
          ]);
          retrievedManga = manga;
          final shown = state;
          if (shown is! HomeSuccess ||
              (manga.isEmpty && shown.latestManga.isEmpty)) return;
          state = HomeSuccess(
            shown.data,
            news: shown.news,
            latestManga: manga,
          );
        }),
      );
    }

    try {
      final incoming = original != null && preferences != null && preferences.hidden.isNotEmpty
          ? await original.getOfficialHomeMedia(
              includeSection: (id) => !preferences.isHidden(id),
            )
          : await activeProvider.getHome();
      if (!current()) return;
      final before = state;
      final shown = before is HomeSuccess ? before : null;
      final items = _applyMedia(incoming, shown?.data ?? const {});
      cache.write(_snapshotKey(scope), items.isEmpty ? null : {'rows': items});
      state = HomeSuccess(
        items,
        news: retrievedNews ?? shown?.news ?? const [],
        latestManga: _showsManga(activeProvider)
            ? retrievedManga ?? shown?.latestManga ?? const []
            : const [],
      );
    } catch (e) {
      if (!current()) return;
      _nativeDemand = null;
      if (state is HomeSuccess) {
        _lastPreservedFailureGeneration = generation;
        return;
      }
      state = HomeError(e.toString());
    }
  }

  static Future<T?> _orNull<T>(Future<T> Function() request) async {
    try {
      return await request();
    } catch (_) {
      return null;
    }
  }
}

@riverpod
class HomeFilter extends _$HomeFilter {
  @override
  ProviderType? build() {
    final storage = ref.read(storageServiceProvider);
    final saved = storage.getHomeCategory();
    if (saved != null) {
      try {
        return ProviderType.values.firstWhere((e) => e.name == saved);
      } catch (_) {}
    }
    return null;
  }

  Future<void> setFilter(ProviderType? type) async {
    state = type;
    final storage = ref.read(storageServiceProvider);
    await storage.setHomeCategory(type?.name);
  }
}
