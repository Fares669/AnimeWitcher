import 'dart:collection';

import 'package:dio/dio.dart';

import '../domain/entity/manga.dart';
import '../domain/entity/multimedia_item.dart';
import 'home_section_titles.dart';

/// Home feeds can succeed partially. An empty successful row clears prior
/// content; a failed/undemanded row does not invalidate its last snapshot.
class ProviderHomeFeed extends MapView<String, List<MultimediaItem>> {
  ProviderHomeFeed(
    Map<String, List<MultimediaItem>> rows, {
    this.failedRows = const {},
    this.skippedRows = const {},
  }) : super(rows);

  final Set<String> failedRows;
  final Set<String> skippedRows;
}

enum ProviderType { movie, series, anime, manga, livestream, other }

class ProviderSeasonConfig {
  const ProviderSeasonConfig({
    required this.past,
    required this.current,
    required this.next,
  });
  final String past, current, next;
}

class ProviderSearchFilterOptions {
  final List<String> statuses;
  final List<String> types;
  final List<String> ageRatings;
  final List<String> countries;
  final List<String> years;
  final List<String> seasons;
  final List<String> genres;
  final List<String> tags;
  final List<String> studios;
  final List<String> sources;
  final List<String> versions;
  final bool singleSelection;

  const ProviderSearchFilterOptions({
    this.statuses = const <String>[],
    this.types = const <String>[],
    this.ageRatings = const <String>[],
    this.countries = const <String>[],
    this.years = const <String>[],
    this.seasons = const <String>[],
    this.genres = const <String>[],
    this.tags = const <String>[],
    this.studios = const <String>[],
    this.sources = const <String>[],
    this.versions = const <String>[],
    this.singleSelection = false,
  });

  bool get isEmpty =>
      statuses.isEmpty &&
      types.isEmpty &&
      ageRatings.isEmpty &&
      countries.isEmpty &&
      years.isEmpty &&
      seasons.isEmpty &&
      genres.isEmpty &&
      tags.isEmpty &&
      studios.isEmpty &&
      sources.isEmpty &&
      versions.isEmpty;

  factory ProviderSearchFilterOptions.fromJson(Map<String, dynamic> json) {
    List<String> read(String key) {
      final value = json[key];
      if (value is! List) return const <String>[];
      return value
          .map((entry) => entry.toString().trim())
          .where((entry) => entry.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }

    return ProviderSearchFilterOptions(
      statuses: read('statuses'),
      types: read('types'),
      ageRatings: read('ageRatings'),
      countries: read('countries'),
      years: read('years'),
      seasons: read('seasons'),
      genres: read('genres'),
      tags: read('tags'),
      studios: read('studios'),
      sources: read('sources'),
      versions: read('versions'),
      singleSelection: json['singleSelection'] == true,
    );
  }
}

class ProviderSearchFilters {
  final Set<String> statuses;
  final Set<String> types;
  final Set<String> ageRatings;
  final Set<String> countries;
  final Set<String> years;
  final Set<String> seasons;
  final Set<String> genres;
  final Set<String> tags;
  final Set<String> studios;
  final Set<String> sources;
  final Set<String> versions;
  final String sort;

  const ProviderSearchFilters({
    this.statuses = const <String>{},
    this.types = const <String>{},
    this.ageRatings = const <String>{},
    this.countries = const <String>{},
    this.years = const <String>{},
    this.seasons = const <String>{},
    this.genres = const <String>{},
    this.tags = const <String>{},
    this.studios = const <String>{},
    this.sources = const <String>{},
    this.versions = const <String>{},
    this.sort = '',
  });

  bool get isEmpty => count == 0;
  bool get isNotEmpty => !isEmpty;

  int get count =>
      statuses.length +
      types.length +
      ageRatings.length +
      countries.length +
      years.length +
      seasons.length +
      genres.length +
      tags.length +
      studios.length +
      sources.length +
      versions.length;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'statuses': statuses.toList(growable: false),
      'types': types.toList(growable: false),
      'ageRatings': ageRatings.toList(growable: false),
      if (countries.isNotEmpty) 'countries': countries.toList(growable: false),
      'years': years.toList(growable: false),
      'seasons': seasons.toList(growable: false),
      'genres': genres.toList(growable: false),
      if (tags.isNotEmpty) 'tags': tags.toList(growable: false),
      if (studios.isNotEmpty) 'studios': studios.toList(growable: false),
      if (sources.isNotEmpty) 'sources': sources.toList(growable: false),
      if (versions.isNotEmpty) 'versions': versions.toList(growable: false),
      'sort': sort,
    };
  }

  ProviderSearchFilters copyWith({
    Set<String>? statuses,
    Set<String>? types,
    Set<String>? ageRatings,
    Set<String>? countries,
    Set<String>? years,
    Set<String>? seasons,
    Set<String>? genres,
    Set<String>? tags,
    Set<String>? studios,
    Set<String>? sources,
    Set<String>? versions,
    String? sort,
  }) {
    return ProviderSearchFilters(
      statuses: statuses ?? this.statuses,
      types: types ?? this.types,
      ageRatings: ageRatings ?? this.ageRatings,
      countries: countries ?? this.countries,
      years: years ?? this.years,
      seasons: seasons ?? this.seasons,
      genres: genres ?? this.genres,
      tags: tags ?? this.tags,
      studios: studios ?? this.studios,
      sources: sources ?? this.sources,
      versions: versions ?? this.versions,
      sort: sort ?? this.sort,
    );
  }
}

class ProviderMediaPage {
  final List<MultimediaItem> items;
  final int nextOffset;
  final bool hasMore;

  const ProviderMediaPage({
    required this.items,
    required this.nextOffset,
    required this.hasMore,
  });
}

class ProviderCharacterPage {
  const ProviderCharacterPage({
    required this.items,
    required this.page,
    required this.hasMore,
  });

  final List<Actor> items;
  final int page;
  final bool hasMore;
}

class ProviderNewsPage {
  final List<NewsItem> items;
  final int nextOffset;
  final bool hasMore;

  const ProviderNewsPage({
    required this.items,
    required this.nextOffset,
    required this.hasMore,
  });
}

abstract class AnimeWitcherProvider {
  /// Unique provider package name.
  String get packageName;

  /// Display Name
  String get name;
  String get mainUrl;
  String get version;
  List<String> get languages;
  Set<ProviderType> get supportedTypes;
  bool get hasSearch => true;
  bool get supportsCharacters => false;
  bool get isDebug => packageName.endsWith('.debug');

  /// Preferred provider-controlled batch sizes for paginated content.
  /// Providers can override these pagination sizes. The default remains 30.
  int get viewAllPageSize => 30;
  int get searchPageSize => 30;

  /// Cancel any pending JS eval for this provider so the queue isn't blocked
  /// by a stale IIFE load after the triggering search was abandoned.
  /// The provider resets itself so the next search retries cleanly.
  void cancelInit() {}

  // Key methods providers must implement
  Future<List<MultimediaItem>> search(String query, {CancelToken? cancelToken});

  bool get supportsSeasons => false;
  Future<ProviderSeasonConfig> getSeasonConfig() async =>
      throw UnsupportedError('المواسم غير مدعومة.');
  Future<List<String>> getAllSeasons({bool refresh = false}) async => [];
  Future<ProviderMediaPage> getSeasonPage(
    String season, {
    int offset = 0,
    int limit = 30,
  }) async => throw UnsupportedError('المواسم غير مدعومة.');
  bool get supportsUpcoming => false;
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) async => throw UnsupportedError('الأعمال القادمة غير مدعومة.');
  bool get supportsBroadcastSchedule => false;
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async => throw UnsupportedError('جدول البث غير مدعوم.');

  Future<ProviderCharacterPage> getCharacterPage({int page = 0}) async {
    return ProviderCharacterPage(
      items: const <Actor>[],
      page: page < 0 ? 0 : page,
      hasMore: false,
    );
  }

  Future<ProviderCharacterPage> searchCharacterPage(
    String query, {
    int page = 0,
    CancelToken? cancelToken,
  }) {
    return getCharacterPage(page: page);
  }

  /// Optional provider-defined search filter values.
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() async {
    return const ProviderSearchFilterOptions();
  }

  /// Filtered search falls back to normal text search for older providers.
  Future<List<MultimediaItem>> searchWithFilters(
    String query,
    ProviderSearchFilters filters, {
    CancelToken? cancelToken,
  }) {
    return search(query, cancelToken: cancelToken);
  }

  /// Loads one search page. Older providers remain compatible through
  /// a bounded slice of their existing search result.
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, 100).toInt();
    final all = await searchWithFilters(
      query,
      filters,
      cancelToken: cancelToken,
    );
    if (safeOffset >= all.length) {
      return ProviderMediaPage(
        items: const <MultimediaItem>[],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }
    final end = (safeOffset + safeLimit).clamp(0, all.length).toInt();
    return ProviderMediaPage(
      items: all.sublist(safeOffset, end),
      nextOffset: end,
      hasMore: end < all.length,
    );
  }

  /// Animation search is opt-in. Providers without a dedicated animation
  /// catalog expose an empty page instead of mixing it into Anime results.
  Future<ProviderMediaPage> searchAnimationPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    return ProviderMediaPage(
      items: const <MultimediaItem>[],
      nextOffset: safeOffset,
      hasMore: false,
    );
  }

  /// Manga/Manhwa search is opt-in. Providers that do not implement it
  /// remain compatible and expose an empty Manga catalog.
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    return ProviderMediaPage(
      items: const <MultimediaItem>[],
      nextOffset: safeOffset,
      hasMore: false,
    );
  }

  /// Optional Manga-specific filter values.
  Future<ProviderSearchFilterOptions> getMangaSearchFilterOptions() async {
    return const ProviderSearchFilterOptions();
  }

  /// Manga details must be implemented explicitly instead of falling through
  /// the Anime details flow.
  Future<MultimediaItem> getMangaDetails(String url) {
    throw UnsupportedError('Manga details are not supported by $name');
  }

  Future<List<MangaChapter>> getMangaChapters(String url) async {
    return const <MangaChapter>[];
  }

  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    return const <MangaPage>[];
  }

  Future<List<MangaPage>> refreshMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) {
    return getMangaChapterPages(mangaUrl, chapter);
  }

  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    return MangaLatestChapterPage(
      items: const <MangaLatestChapter>[],
      nextOffset: safeOffset,
      hasMore: false,
    );
  }

  /// Loads New Chapters beyond its compact Home shelf.
  ///
  /// Providers without a separate full feed retain their regular pagination.
  Future<MangaLatestChapterPage> getLatestMangaViewAllPage({int offset = 0}) {
    return getLatestMangaPage(offset: offset, limit: 30);
  }

  // Returns categorized content (Section Name -> Items)
  Future<Map<String, List<MultimediaItem>>> getHome();

  /// The latest episode preview and its original section name for pagination.
  Future<MapEntry<String, List<MultimediaItem>>?>
  getLatestHomeEpisodes() async {
    final home = await getHome();
    return home.entries
        .where((entry) => isLatestEpisodesSectionTitle(entry.key))
        .firstOrNull;
  }

  /// Loads the compact news feed shown on the provider home page.
  ///
  /// Older providers can leave the default empty implementation in place;
  /// this keeps news optional and prevents it from being mixed into anime
  /// sections.
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async {
    return const ProviderNewsPage(
      items: <NewsItem>[],
      nextOffset: 0,
      hasMore: false,
    );
  }

  /// Loads the full provider news list.
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) {
    return getHomeNewsPage(offset: offset, limit: limit);
  }

  /// Loads the complete content for one provider home section.
  ///
  /// Providers that do not support lazy sections automatically fall
  /// back to their existing [getHome] result.
  Future<List<MultimediaItem>> getHomeSection(String sectionName) async {
    final home = await getHome();
    return home[sectionName] ?? const <MultimediaItem>[];
  }

  /// Loads one provider Home section page.
  Future<ProviderMediaPage> getHomeSectionPage(
    String sectionName, {
    int offset = 0,
    int limit = 30,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, 100).toInt();
    final all = await getHomeSection(sectionName);
    if (safeOffset >= all.length) {
      return ProviderMediaPage(
        items: const <MultimediaItem>[],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }
    final end = (safeOffset + safeLimit).clamp(0, all.length).toInt();
    return ProviderMediaPage(
      items: all.sublist(safeOffset, end),
      nextOffset: end,
      hasMore: end < all.length,
    );
  }

  Future<MultimediaItem> getDetails(String url);

  /// Drops in-memory detail/episode caches for [url] so the next fetch hits
  /// the server. Used by pull-to-refresh on the anime details page.
  void invalidateDetailCaches(String url) {}

  /// Drops stale HTTP sockets and failed catalog TTL so Retry after reconnect
  /// issues a real request instead of reusing the offline failure.
  void prepareForNetworkRetry() {}

  /// Whether this provider exposes optional detail sections through separate
  /// requests. Controllers can then render every section as soon as it arrives.
  bool get supportsIndependentDetailSections => false;

  /// Loads cast independently from the main metadata request.
  Future<List<Actor>> getCast(String url) async {
    final details = await getDetails(url);
    return details.cast ?? const <Actor>[];
  }

  /// Loads trailers independently from the main metadata request.
  Future<List<Trailer>> getTrailers(String url) async {
    final details = await getDetails(url);
    return details.trailers ?? const <Trailer>[];
  }

  /// Loads franchise-related titles independently.
  Future<List<MultimediaItem>> getRelated(String url) async {
    final details = await getDetails(url);
    return details.related ?? const <MultimediaItem>[];
  }

  /// Related titles plus whether a المزيد tile should open the full list.
  ///
  /// [includeAll] resolves every `related_anime_ids` entry; the details tab
  /// preview hydrates at most five titles when more than six exist.
  Future<RelatedAnimePage> getRelatedPage(
    String url, {
    bool includeAll = false,
  }) async {
    return RelatedAnimePage(items: await getRelated(url));
  }

  /// Similar titles plus whether a المزيد tile should open the full list.
  ///
  /// [includeAll] pages Algolia `series_similar` until the complete hit list
  /// is collected. The details tab preview uses `hitsPerPage` 11.
  Future<SimilarAnimePage> getRecommendationsPage(
    String url, {
    bool includeAll = false,
  }) async {
    return SimilarAnimePage(items: await getRecommendations(url));
  }

  /// Loads similar recommendations independently.
  Future<List<MultimediaItem>> getRecommendations(String url) async {
    final details = await getDetails(url);
    return details.recommendations ?? const <MultimediaItem>[];
  }

  /// Loads the next-airing entry independently from the main details request.
  ///
  /// Providers should return null until episode, time, and season are all known.
  Future<NextAiring?> getNextAiring(String url) async {
    final details = await getDetails(url);
    return details.nextAiring;
  }

  /// Loads episodes independently from the metadata/details request.
  ///
  /// Older providers remain compatible because the default implementation
  /// falls back to [getDetails] and extracts its embedded episodes.
  Future<List<Episode>> getEpisodes(String url) async {
    final details = await getDetails(url);
    return details.episodes ?? const <Episode>[];
  }

  /// Loads optional episode artwork and season/episode numbering separately.
  ///
  /// This must never be required for rendering the initial episode list.
  Future<List<Episode>> getEpisodeMetadata(String url) async {
    return const <Episode>[];
  }

  /// Lists sources that can be presented to the user before expensive
  /// extraction. Providers with no deferred extraction can keep the default.
  Future<List<StreamResult>> loadStreamSources(String url) {
    return loadStreams(url);
  }

  /// True when [url] represents a user-selected source token that must bypass
  /// automatic quality/source preference logic.
  bool isExplicitStreamSelection(String url) => false;

  /// Download entitlement may differ from playback entitlement.
  Future<List<StreamResult>> loadDownloadStreamSources(String url) =>
      loadStreamSources(url);
  Future<List<StreamResult>> loadDownloadStreams(String url) =>
      loadStreams(url);

  // Resolves a playable stream URL. Deferred providers may accept one of the
  // opaque URLs returned by [loadStreamSources].
  Future<List<StreamResult>> loadStreams(String url);
}
