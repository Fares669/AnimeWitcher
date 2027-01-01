import 'dart:async' show Completer, TimeoutException;
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:html_unescape/html_unescape.dart';

import '../../account/animewitcher_character_models.dart';
import '../../account/animewitcher_sync_ids.dart';
import '../../domain/entity/manga.dart';
import '../../domain/entity/multimedia_item.dart';
import '../../domain/entity/native_upcoming_airing.dart';
import '../../network/bounded_batch_scheduler.dart';
import '../../network/next_airing_timeout.dart';
import '../../network/stale_connection_retry.dart';
import '../../storage/settings_repository.dart';
import '../../utils/franchise_works.dart';
import '../../utils/native_anime_catalogue_ids.dart';
import '../../utils/airing_time.dart';
import '../../utils/digit_normalization.dart';
import '../../utils/storyblok_image.dart';
import '../../utils/anizip_episode_titles.dart';
import '../../utils/episode_label.dart';
import '../../utils/artwork_host_fallback.dart';
import '../../utils/safe_uri.dart';
import '../base_provider.dart';
import '../home_section_titles.dart';
import 'animewitcher_episode_intro.dart';
import 'animewitcher_manga_mapping.dart';
import 'animewitcher_studio_filter_values.dart';
import 'mediafire_utils.dart';
import 'server_extraction_utils.dart';
import 'witanime_playback.dart';
import 'witanime_transport.dart';

part 'animewitcher_native_cast.dart';
part 'animewitcher_native_detail_seed.dart';
part 'animewitcher_manga_preview_seed.dart';
part 'animewitcher_upcoming_airing.dart';

class AnimeWitcherSeasonConfig extends ProviderSeasonConfig {
  const AnimeWitcherSeasonConfig({
    required super.past,
    required super.current,
    required super.next,
  });
}

const List<String> animeWitcherBroadcastDays = <String>[
  'السبت',
  'الأحد',
  'الإثنين',
  'الثلاثاء',
  'الأربعاء',
  'الخميس',
  'الجمعة',
];

/// APK `AnimeListFragment.getQuery` page size. Firestore security rules
/// reject `anime_list` ranking list queries with `limit > 24` (HTTP 403).
const int animeWitcherRankingPageSize = 24;

/// Anime Details 1.5.0 requests ten matching news articles at a time.
const int animeWitcherRelatedNewsPageSize = 10;

enum AnimeWitcherGlobalRanking { all, continuing, movies, series, ova, ona }

extension AnimeWitcherGlobalRankingInfo on AnimeWitcherGlobalRanking {
  String get queryType => switch (this) {
    AnimeWitcherGlobalRanking.all => 'all_ranking_mal',
    AnimeWitcherGlobalRanking.continuing => 'continuing_ranking_mal',
    AnimeWitcherGlobalRanking.movies => 'movies_ranking_mal',
    AnimeWitcherGlobalRanking.series => 'series_ranking_mal',
    AnimeWitcherGlobalRanking.ova => 'ova_ranking_mal',
    AnimeWitcherGlobalRanking.ona => 'ona_ranking_mal',
  };

  String get arabicTitle => switch (this) {
    AnimeWitcherGlobalRanking.all => 'أفضل الأنميات',
    AnimeWitcherGlobalRanking.continuing => 'أفضل الأنميات المستمرة',
    AnimeWitcherGlobalRanking.movies => 'أفضل الأفلام',
    AnimeWitcherGlobalRanking.series => 'أفضل المسلسلات',
    AnimeWitcherGlobalRanking.ova => 'أفضل الاوفا',
    AnimeWitcherGlobalRanking.ona => 'أفضل الاونا',
  };

  String get englishTitle => switch (this) {
    AnimeWitcherGlobalRanking.all => 'Top anime',
    AnimeWitcherGlobalRanking.continuing => 'Top ongoing anime',
    AnimeWitcherGlobalRanking.movies => 'Top movies',
    AnimeWitcherGlobalRanking.series => 'Top series',
    AnimeWitcherGlobalRanking.ova => 'Top OVA',
    AnimeWitcherGlobalRanking.ona => 'Top ONA',
  };

  String? get filterField => switch (this) {
    AnimeWitcherGlobalRanking.all => null,
    AnimeWitcherGlobalRanking.continuing => 'details.state',
    AnimeWitcherGlobalRanking.movies => 'type',
    AnimeWitcherGlobalRanking.series => 'type',
    AnimeWitcherGlobalRanking.ova => 'type',
    AnimeWitcherGlobalRanking.ona => 'type',
  };

  String? get filterValue => switch (this) {
    AnimeWitcherGlobalRanking.all => null,
    AnimeWitcherGlobalRanking.continuing => 'مستمر',
    AnimeWitcherGlobalRanking.movies => 'فيلم',
    AnimeWitcherGlobalRanking.series => 'مسلسل',
    AnimeWitcherGlobalRanking.ova => 'اوفا',
    AnimeWitcherGlobalRanking.ona => 'اونا',
  };
}

typedef NativeAnimeSearchScope = ({
  DateTime configuration,
  bool hideEcchi,
  bool highQualityPosters,
});

typedef AnimeWitcherMalIdResolver = Future<List<Map<String, dynamic>>> Function(
  Iterable<int> malIds,
);

/// Native AnimeWitcher implementation used during the JS-to-native migration.
///
/// It mirrors the current plugin's Firestore/Algolia metadata, independent
/// detail sections, optional AniZip episode artwork, and MF/ST/PD playback
/// paths while the JavaScript provider remains installed for verification.
class AnimeWitcherNativeProvider extends AnimeWitcherProvider {
  AnimeWitcherNativeProvider(
    this._dio,
    this._settings, {
    AnimeWitcherMalIdResolver? resolveAnimeByMalIds,
    bool Function()? isEcchiHidden,
    String algoliaSearchApiKey = const String.fromEnvironment(
      'ANIMEWITCHER_ALGOLIA_SEARCH_API_KEY',
    ),
  }) : _resolveAnimeByMalIds = resolveAnimeByMalIds,
       _isEcchiHidden = isEcchiHidden ?? _ecchiIsVisible,
       _configuredAlgoliaSearchKey = algoliaSearchApiKey.trim(),
       _algoliaApiKey = algoliaSearchApiKey.trim();

  final Dio _dio;
  late final _goFileResolver = WitanimePlaybackResolver(
    DioWitanimeTransport(dio: _dio),
  );
  final SettingsRepository _settings;
  final AnimeWitcherMalIdResolver? _resolveAnimeByMalIds;
  final bool Function() _isEcchiHidden;
  final HtmlUnescape _unescape = HtmlUnescape();

  _UpcomingAiringCache _upcomingAiring = _UpcomingAiringCache();
  Object? _upcomingAiringScope;

  /// Hydrate the last account-scoped result synchronously before Home paints.
  /// A new session owns a new cache instance, so an old session's outstanding
  /// reads cannot overwrite another account's timing or denial state.
  void prepareUpcomingAiringScope(
    Object scope,
    Map<String, NativeUpcomingAiringRecord> saved,
  ) {
    if (_upcomingAiringScope != scope) {
      _upcomingAiringScope = scope;
      _upcomingAiring = _UpcomingAiringCache();
    }
    _upcomingAiring.restore(saved);
  }

  Map<String, NativeUpcomingAiringRecord>? upcomingAiringSnapshot(
    Object scope,
    Iterable<MultimediaItem> watching,
  ) => _upcomingAiringScope == scope ? _upcomingAiring.snapshot(watching) : null;

  /// Same scheduled deadlines as Broadcast, limited to known Watching IDs;
  /// never walks the weekly catalogue or requests episode numbers.
  Future<void> refreshUpcomingAiring(
    Iterable<MultimediaItem> watching, {
    DateTime Function() now = DateTime.now,
    bool Function()? isDemanded,
    bool retry = false,
    VoidCallback? onBatchUpdated,
  }) => _upcomingAiring.refresh(
    this, watching, now, isDemanded, retry, onBatchUpdated,
  );

  List<MultimediaItem> cachedUpcomingAiring(
    Iterable<MultimediaItem> watching, {
    DateTime? now,
  }) => _upcomingAiring.project(this, watching, now ?? DateTime.now());

  bool hasCompleteUpcomingAiring(
    Iterable<MultimediaItem> watching, {
    DateTime? now,
  }) => _upcomingAiring.isComplete(watching, now ?? DateTime.now());

  /// The account preference that can change native discovery pages.
  bool get hidesEcchiInDiscovery => _isEcchiHidden();

  /// Local inputs that can change a broadcast page after account storage moves.
  ({bool hideEcchi, bool highQualityPosters}) get broadcastScheduleInputs => (
    hideEcchi: hidesEcchiInDiscovery,
    highQualityPosters: _useHighQualityPosters,
  );

  /// Only a still-warm native search configuration can transfer a page. The
  /// expiration changes on refresh/retry; private credentials stay here.
  NativeAnimeSearchScope? get _committedAnimeSearchScope {
    final configuration = _remoteConstantsExpiresAt;
    if (!_isSearchActive ||
        _remoteConstantsRequest != null ||
        !configuration.isAfter(DateTime.now())) {
      return null;
    }
    return (
      configuration: configuration,
      hideEcchi: hidesEcchiInDiscovery,
      highQualityPosters: _useHighQualityPosters,
    );
  }

  bool canTransferCommittedAnimePage(NativeAnimeSearchScope scope) {
    final current = _committedAnimeSearchScope;
    return current != null &&
        identical(current.configuration, scope.configuration) &&
        current == scope;
  }

  static const String _baseUrl = 'https://animewitcher.com';
  static const String _firestoreProjectId = 'animewitcher-1c66d';
  static const String _defaultAlgoliaAppId = '5UIU27G8CZ';
  static const String _aniZipUrl = 'https://api.ani.zip/mappings';

  String _algoliaAppId = _defaultAlgoliaAppId;
  final String _configuredAlgoliaSearchKey;
  String _algoliaApiKey;
  bool _usingConfiguredAlgoliaSearchKey = true;
  String _algoliaBrowseApiKey = '';
  bool _loadedSavedCatalogSettings = false;
  static final _validAlgoliaAppId = RegExp(r'^[A-Za-z0-9]+$');

  /// From `Settings/constants.search_settings.is_search_active`. Defaults to
  /// true so a missing field keeps the production Algolia catalogs working.
  bool _isSearchActive = true;
  Map<String, dynamic> _searchSettings2 = <String, dynamic>{};
  String _serverLoadType = '';
  final Map<String, Map<String, dynamic>> _animeDocumentCache =
      <String, Map<String, dynamic>>{};
  final Map<String, DateTime> _animeDocumentExpiresAt = <String, DateTime>{};
  final Map<String, Future<Map<String, dynamic>>> _animeDocumentRequests =
      <String, Future<Map<String, dynamic>>>{};
  final Map<String, Map<String, dynamic>> _posterFieldsCache =
      <String, Map<String, dynamic>>{};
  final Map<String, DateTime> _posterFieldsExpiresAt = <String, DateTime>{};
  final _posterFieldsRequests = <String, Future<Map<String, dynamic>?>>{};
  final Map<String, Map<String, dynamic>> _detailSourceCache =
      <String, Map<String, dynamic>>{};
  final Map<String, DateTime> _detailSourceExpiresAt = <String, DateTime>{};
  final Map<String, Future<Map<String, dynamic>>> _detailSourceRequests =
      <String, Future<Map<String, dynamic>>>{};
  final _mangaPreviewSeeds = _MangaPreviewSeeds();

  /// Manga preview/catalog reads never request artwork bytes or chapter data.
  MultimediaItem? cachedMangaPreview(MultimediaItem item) =>
      _mangaPreviewSeeds.cached(this, item);

  /// Readiness does not need a materialized preview. Preserve virtual
  /// cachedMangaPreview behavior for alternate/test provider subclasses.
  bool hasCachedMangaPreview(MultimediaItem item) =>
      runtimeType != AnimeWitcherNativeProvider
          ? cachedMangaPreview(item) != null
          : _mangaPreviewSeeds.isReady(this, item);

  @visibleForTesting
  int get debugMangaPreviewProjections => _mangaPreviewSeeds._debugProjections;

  Future<MultimediaItem?> loadMangaPreview(MultimediaItem item) =>
      _mangaPreviewSeeds.load(this, item);

  Future<void> prefetchMangaPreviewSeeds(Iterable<MultimediaItem> items) =>
      _mangaPreviewSeeds.prefetch(this, items);

  final Map<String, MultimediaItem> _mangaDetailsCache =
      <String, MultimediaItem>{};
  final Map<String, DateTime> _mangaDetailsExpiresAt = <String, DateTime>{};
  final _mangaDetailsRequests = <String, Future<MultimediaItem>>{};
  final Map<String, List<MangaChapter>> _mangaChapterCache =
      <String, List<MangaChapter>>{};
  final Map<String, DateTime> _mangaChapterExpiresAt = <String, DateTime>{};
  final Map<String, List<MangaPage>> _mangaPageCache =
      <String, List<MangaPage>>{};
  final Map<String, DateTime> _mangaPageExpiresAt = <String, DateTime>{};
  List<MangaLatestChapter>? _latestMangaCache;
  DateTime _latestMangaExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, List<_EpisodeRecord>> _episodeRecordCache =
      <String, List<_EpisodeRecord>>{};
  final Map<String, DateTime> _episodeRecordExpiresAt = <String, DateTime>{};
  final Map<String, Future<List<_EpisodeRecord>>> _episodeRecordRequests =
      <String, Future<List<_EpisodeRecord>>>{};
  final Map<int, Map<String, dynamic>> _animeByMalIdCache =
      <int, Map<String, dynamic>>{};
  final Map<int, DateTime> _animeByMalIdExpiresAt = <int, DateTime>{};
  final Map<int, Future<void>> _malIdResolutionRequests = <int, Future<void>>{};
  final _nativeFranchiseRequests = <String, Future<List<dynamic>>>{};
  final _animeListMalIdRequests = <String, Future<_AnimeListMalIdBatch>>{};
  int _debugMalIdBatchDocumentDecodes = 0;

  @visibleForTesting
  int get debugMalIdBatchDocumentDecodes => _debugMalIdBatchDocumentDecodes;
  final _aniZipEpisodeMappingRequests = <int, Future<Map<String, dynamic>?>>{};
  final _characterDocumentRequests = <String, Future<Map<String, dynamic>>>{};
  final _trailerVideoIdRequests = <String, Future<String>>{};
  List<AnimeWitcherHomeSection>? _officialHomeSectionsCache;
  DateTime _officialHomeSectionsExpiresAt = DateTime.fromMillisecondsSinceEpoch(
    0,
  );
  Future<List<AnimeWitcherHomeSection>>? _officialHomeSectionsRequest;
  DateTime _remoteConstantsExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _remoteConstantsRequest;
  String _seasonPast = '';
  String _seasonCurrent = '';
  String _seasonNext = '';
  List<String>? _allSeasonsCache;
  DateTime _allSeasonsExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<List<String>>? _allSeasonsRequest;
  Map<String, List<MultimediaItem>>? _broadcastScheduleCache;
  DateTime _broadcastScheduleExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<Map<String, List<MultimediaItem>>>? _broadcastScheduleRequest;
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';

  static const List<String> _mangaLekMirrorHosts = <String>[
    'manga-leko.net',
    'mangalik.net',
    'lekmanga.online',
    'like-manga.net',
    'lekmanga.site',
    'manga-leko.site',
  ];
  static const Duration _httpTimeout = Duration(seconds: 15);
  static const Duration _algoliaConnectTimeout = Duration(milliseconds: 2000);
  static const Duration _algoliaReadTimeout = Duration(milliseconds: 5000);
  static const int _comingSoonHitsPerPage = 100;
  static const int _mainListBrowseHitsPerPage = 100;
  static const int _scheduleHitsPerPage = 12;
  static const int _homeViewMoreHitsPerPage = 200;
  static const int _newsListHitsPerPage = 1000;
  static const int _newsFirestoreLimit = 5;
  static const int _similarHitsPerPage = 11;
  static const int _firestoreMainQueryLimit = 24;
  static const Duration _serverTimeout = Duration(seconds: 6);
  static const Duration _streamTimeout = Duration(seconds: 12);
  static const Duration _mediaFireTimeout = Duration(seconds: 30);
  static const Duration _aniZipTimeout = Duration(seconds: 12);
  static const Duration _remoteConstantsTtl = Duration(hours: 6);
  static const Duration _homeSectionsTtl = Duration(minutes: 30);
  static const Duration _detailDataTtl = Duration(minutes: 2);
  static const Duration _broadcastScheduleTtl = Duration(minutes: 2);
  static const Duration _episodeDataTtl = Duration(minutes: 1);
  static const Duration _relatedDataTtl = Duration(minutes: 5);
  static const Duration _posterFieldsTtl = Duration(hours: 6);
  static const int _posterBatchSize = 30;
  // Home sections are independent Algolia requests. Bound their fan-out so a
  // remotely configured home layout cannot monopolize sockets or UI parsing.
  static const int _homeSectionConcurrency = 3;
  static const int _previewSize = 10;
  static const int _similarAllHitsPerPage = 100;
  static const int _similarAllMaxPages = 10;

  static bool _ecchiIsVisible() => false;

  bool get _useAniZipEpisodeImages =>
      _settings.isEpisodeImagesFromAniZipEnabled();

  bool get _useHighQualityPosters => _settings.isHighQualityPostersEnabled();

  @override
  String get packageName => 'com.fares669.animewitcher.native';

  @override
  bool get supportsCharacters => true;

  @override
  String get name => 'AnimeWitcher';

  @override
  String get mainUrl => _baseUrl;

  @override
  String get version => '0.2.0';

  @override
  List<String> get languages => const <String>['ar'];

  @override
  Set<ProviderType> get supportedTypes => const <ProviderType>{
    ProviderType.anime,
    ProviderType.manga,
    ProviderType.movie,
  };

  @override
  int get viewAllPageSize => 30;

  @override
  int get searchPageSize => 30;

  @override
  bool get supportsIndependentDetailSections => true;

  Options _jsonOptions({
    Map<String, String>? headers,
    Duration timeout = _httpTimeout,
  }) {
    return Options(
      headers: <String, String>{
        'Accept': 'application/json',
        'User-Agent': _userAgent,
        ...?headers,
      },
      sendTimeout: timeout,
      receiveTimeout: timeout,
    );
  }

  // Dio's JSON transformer expects a single value. Let the Firestore stream
  // reader handle both a JSON value and newline-delimited response rows.
  Options _firestoreStreamOptions({Duration timeout = _httpTimeout}) =>
      _jsonOptions(timeout: timeout)..responseType = ResponseType.plain;

  Iterable<Map<String, dynamic>> _firestoreStreamRows(dynamic raw) sync* {
    if (raw is String) {
      final body = raw.trim();
      try {
        raw = jsonDecode(body);
      } on FormatException {
        if (body.isEmpty) rethrow;
        for (final line in LineSplitter.split(body)) {
          if (line.trim().isEmpty) continue;
          final row = jsonDecode(line);
          if (row is! Map) {
            throw const FormatException('Invalid Firestore stream row');
          }
          yield _readHitMap(row);
        }
        return;
      }
    }
    if (raw is Map) {
      yield _readHitMap(raw);
      return;
    }
    if (raw is! List) throw const FormatException('Invalid Firestore stream');
    for (final row in raw) {
      if (row is! Map) {
        throw const FormatException('Invalid Firestore stream row');
      }
      yield _readHitMap(row);
    }
  }

  bool _isFirestoreErrorRow(Map<String, dynamic> row) =>
      row.containsKey('error') ||
      row.containsKey('code') ||
      row.containsKey('status');

  Map<String, Map<String, dynamic>?> _firestoreBatchFields(
    dynamic raw,
    Map<String, String> expected,
  ) {
    final fieldsById = <String, Map<String, dynamic>?>{};
    for (final row in _firestoreStreamRows(raw)) {
      if (_isFirestoreErrorRow(row)) {
        throw StateError('AnimeWitcher Firestore batch failed.');
      }
      final isFound = row.containsKey('found');
      final isMissing = row.containsKey('missing');
      if (!isFound &&
          !isMissing &&
          (row.containsKey('readTime') || row.containsKey('transaction'))) {
        continue;
      }
      if (isFound == isMissing) {
        throw const FormatException('Invalid Firestore batch result');
      }
      final found = row['found'];
      if (isFound &&
          (found is! Map ||
              (found.containsKey('fields') && found['fields'] is! Map))) {
        throw const FormatException('Invalid Firestore document');
      }
      final id = expected[isFound ? found['name'] : row['missing']];
      if (id == null || fieldsById.containsKey(id)) {
        throw const FormatException('Unexpected Firestore batch document');
      }
      fieldsById[id] = isFound ? _firestoreFields(found['fields']) : null;
    }
    // Do not expose earlier rows if the stream ends with an error. Callers
    // decide whether complete responses are required or partial data is useful.
    return fieldsById;
  }

  dynamic _decodeData(dynamic raw) {
    if (raw is String) {
      try {
        return jsonDecode(raw);
      } catch (_) {
        return null;
      }
    }
    return raw;
  }

  int _debugMapNormalizations = 0;

  @visibleForTesting
  int get debugMapNormalizations => _debugMapNormalizations;

  Map<String, dynamic> _map(dynamic raw) {
    assert(() {
      _debugMapNormalizations++;
      return true;
    }());
    raw = _decodeData(raw);
    if (raw is! Map) return <String, dynamic>{};
    return raw.map<String, dynamic>(
      (dynamic key, dynamic value) =>
          MapEntry<String, dynamic>(key.toString(), value),
    );
  }

  // JSON projections only inspect these maps. Keep [_map] for output that
  // needs ownership, and for normalizing legacy strings/non-JSON maps.
  Map<String, dynamic> _readHitMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    return _map(raw);
  }

  List<dynamic> _list(dynamic raw) {
    raw = _decodeData(raw);
    return raw is List ? raw : const <dynamic>[];
  }

  Future<({bool reachedServer, Map<String, dynamic> json})> _getJsonResult(
    String url, {
    CancelToken? cancelToken,
    Duration timeout = _httpTimeout,
    Map<String, String>? headers,
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: _jsonOptions(headers: headers, timeout: timeout),
      );
      if ((response.statusCode ?? 0) < 200 ||
          (response.statusCode ?? 0) >= 300) {
        return (reachedServer: false, json: <String, dynamic>{});
      }
      return (reachedServer: true, json: _map(response.data));
    } on DioException {
      return (reachedServer: false, json: <String, dynamic>{});
    }
  }

  Future<Map<String, dynamic>?> _getJson(
    String url, {
    CancelToken? cancelToken,
    Duration timeout = _httpTimeout,
    Map<String, String>? headers,
  }) async {
    final result = await _getJsonResult(
      url,
      cancelToken: cancelToken,
      timeout: timeout,
      headers: headers,
    );
    if (!result.reachedServer || result.json.isEmpty) return null;
    return result.json;
  }

  String _encodeFirestorePath(String path) {
    return path
        .split('/')
        .map((segment) {
          if (segment.isEmpty) return segment;

          // Keep provider/document IDs raw inside the app and percent-encode each
          // Firestore REST path segment exactly once at the network boundary.
          // This preserves Unicode, literal `%`, and even valid-looking literals
          // such as `%20` without double-decoding or double-encoding.
          return safeEncodeUriComponent(segment);
        })
        .join('/');
  }

  String _firestoreUrl(String path) {
    return 'https://firestore.googleapis.com/v1/projects/'
        '${Uri.encodeComponent(_firestoreProjectId)}'
        '/databases/(default)/documents/${_encodeFirestorePath(path)}';
  }

  String _firestoreBatchGetUrl() {
    return 'https://firestore.googleapis.com/v1/projects/'
        '${Uri.encodeComponent(_firestoreProjectId)}'
        '/databases/(default)/documents:batchGet';
  }

  /// Resource name for a request body, where Firestore expects raw ids rather
  /// than the percent-encoded segments used in URLs.
  String _firestoreDocumentName(String path) {
    return 'projects/$_firestoreProjectId/databases/(default)/documents/$path';
  }

  String _firestoreRunQueryUrl([String parent = '']) {
    final base =
        'https://firestore.googleapis.com/v1/projects/'
        '${Uri.encodeComponent(_firestoreProjectId)}'
        '/databases/(default)/documents';
    final cleanParent = parent.trim();
    return cleanParent.isEmpty
        ? '$base:runQuery'
        : '$base/${_encodeFirestorePath(cleanParent)}:runQuery';
  }

  // These transport wrappers are only read synchronously. Arrays, field maps
  // and geo points still get their own decoded containers before caching.
  dynamic _firestoreValue(dynamic raw) {
    final value = _readHitMap(raw);
    if (value.isEmpty) return null;
    if (value.containsKey('stringValue')) {
      return value['stringValue']?.toString() ?? '';
    }
    if (value.containsKey('integerValue')) {
      return int.tryParse(value['integerValue']?.toString() ?? '') ?? 0;
    }
    if (value.containsKey('doubleValue')) {
      final rawDouble = value['doubleValue'];
      if (rawDouble is num) return rawDouble.toDouble();
      return double.tryParse(rawDouble?.toString() ?? '') ?? 0.0;
    }
    if (value.containsKey('booleanValue')) return value['booleanValue'] == true;
    if (value.containsKey('timestampValue')) {
      return value['timestampValue']?.toString() ?? '';
    }
    if (value.containsKey('nullValue')) return null;
    if (value.containsKey('referenceValue')) {
      return value['referenceValue']?.toString() ?? '';
    }
    if (value.containsKey('bytesValue'))
      return value['bytesValue']?.toString() ?? '';
    if (value.containsKey('geoPointValue')) return _map(value['geoPointValue']);

    // Missing and other non-object children cannot decode to a composite
    // wrapper. Preserve legacy string normalization and array-first priority.
    final rawArray = value['arrayValue'];
    if (rawArray is Map || rawArray is String) {
      final arrayValue = _readHitMap(rawArray);
      if (arrayValue.isNotEmpty) {
        return _list(arrayValue['values'])
            .map<dynamic>(_firestoreValue)
            .toList(growable: false);
      }
    }
    final rawMap = value['mapValue'];
    if (rawMap is Map || rawMap is String) {
      final mapValue = _readHitMap(rawMap);
      if (mapValue.isNotEmpty) return _firestoreFields(mapValue['fields']);
    }
    return null;
  }

  Map<String, dynamic> _firestoreFields(dynamic raw) {
    final fields = _readHitMap(raw);
    final output = <String, dynamic>{};
    for (final entry in fields.entries) {
      output[entry.key] = _firestoreValue(entry.value);
    }
    return output;
  }

  // Firestore resource identity uses the literal final segment. Unlike
  // _lastPathSegment, a trailing separator denotes an empty segment.
  String _literalDocumentId(String name) =>
      name.substring(name.lastIndexOf('/') + 1);

  Map<String, dynamic> _firestoreDocumentHit(dynamic raw) {
    final document = _readHitMap(raw);
    if (document.isEmpty) return <String, dynamic>{};
    final hit = _firestoreFields(document['fields']);
    final name = _text(document['name']);
    final id = name.isEmpty ? '' : _literalDocumentId(name);
    if (id.isNotEmpty) {
      hit.putIfAbsent('objectID', () => id);
      hit.putIfAbsent('anime_id', () => id);
      hit.putIfAbsent('path', () => id);
    }
    return hit;
  }

  Future<List<dynamic>?> _firestoreRestRunQueryIfOk(
    Map<String, dynamic> structuredQuery, {
    String parent = '',
    Duration timeout = _httpTimeout,
    CancelToken? cancelToken,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        _firestoreRunQueryUrl(parent),
        data: <String, dynamic>{'structuredQuery': structuredQuery},
        cancelToken: cancelToken,
        options: _jsonOptions(timeout: timeout),
      );
      if ((response.statusCode ?? 0) < 200 ||
          (response.statusCode ?? 0) >= 300) {
        return null;
      }
      return _list(response.data);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) rethrow;
      return null;
    }
  }

  Future<List<dynamic>> _firestoreRestRunQuery(
    Map<String, dynamic> structuredQuery, {
    String parent = '',
    Duration timeout = _httpTimeout,
    CancelToken? cancelToken,
  }) async {
    return await _firestoreRestRunQueryIfOk(
          structuredQuery,
          parent: parent,
          timeout: timeout,
          cancelToken: cancelToken,
        ) ??
        const <dynamic>[];
  }

  Future<Map<String, dynamic>> _firestoreDocumentFields(
    String path, {
    Duration timeout = _httpTimeout,
  }) async {
    final payload = await _getJson(_firestoreUrl(path), timeout: timeout);
    if (payload == null) return <String, dynamic>{};
    return _firestoreFields(payload['fields']);
  }

  Future<Response<String>?> _getText(
    String url, {
    Duration timeout = _httpTimeout,
    Map<String, String>? headers,
  }) async {
    try {
      final response = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: true,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 400,
          headers: <String, String>{'User-Agent': _userAgent, ...?headers},
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );
      return response;
    } on DioException {
      return null;
    }
  }

  Future<void> _refreshRemoteConstants({bool force = false}) async {
    final now = DateTime.now();
    if (!force && _remoteConstantsExpiresAt.isAfter(now)) return;
    final inFlight = _remoteConstantsRequest;
    if (inFlight != null) return inFlight;

    final request = () async {
      var fields = await _firestoreConstantsFields();
      if (fields.isEmpty) {
        fields = await _loadConstantsFromAlgoliaFallback();
      }
      if (fields.isEmpty) {
        _restoreSavedCatalogSettings();
        return;
      }
      await _applyRemoteConstants(fields);
      _remoteConstantsExpiresAt = DateTime.now().add(_remoteConstantsTtl);
    }();
    _remoteConstantsRequest = request;
    try {
      await request;
    } finally {
      if (identical(_remoteConstantsRequest, request)) {
        _remoteConstantsRequest = null;
      }
    }
  }

  Future<Map<String, dynamic>> _firestoreConstantsFields() async {
    final result = await _getJsonResult(_firestoreUrl('Settings/constants'));
    if (!result.reachedServer) return const <String, dynamic>{};
    return _firestoreFields(result.json['fields']);
  }

  Future<Map<String, dynamic>> _loadConstantsFromAlgoliaFallback() async {
    if (_searchSettings2.isEmpty) {
      _searchSettings2 = _settings.getAnimeWitcherSearchSettings2();
    }
    final appId = _searchSettings2AppId(_searchSettings2);
    final apiKey = _searchSettings2ApiKey(_searchSettings2);
    if (appId.isEmpty || apiKey.isEmpty) return const <String, dynamic>{};
    final payload = await _algoliaSdkGet(
      appId: appId,
      apiKey: apiKey,
      path: '/1/indexes/Settings/constants',
    );
    if (payload == null) return const <String, dynamic>{};
    if (payload['fields'] is Map) {
      final fields = _firestoreFields(payload['fields']);
      if (fields.isNotEmpty) return fields;
    }
    return payload;
  }

  String _catalogSettingsAppId(Map<String, dynamic> settings) => _text(
    settings['app_id_v3'] ?? settings['app_id'] ?? settings['application_id'],
  );

  String _catalogSettingsSearchKey(Map<String, dynamic> settings) =>
      _text(settings['api_key'] ?? settings['search_api_key']);

  void _restoreSavedCatalogSettings() {
    if (_loadedSavedCatalogSettings) return;
    _loadedSavedCatalogSettings = true;
    final saved = _settings.getAnimeWitcherSearchSettings();
    // A cached key needs an explicit matching application.
    if (_validAlgoliaAppId.hasMatch(_catalogSettingsAppId(saved)) &&
        _catalogSettingsSearchKey(saved).isNotEmpty) {
      _applyCatalogSearchSettings(saved);
    }
  }

  void _applyCatalogSearchSettings(Map<String, dynamic> settings) {
    final appId = _catalogSettingsAppId(settings);
    final apiKey = _catalogSettingsSearchKey(settings);
    final browseKey = _text(
      settings['browse_api_key'] ?? settings['browseApiKey'],
    );
    final previousAppId = _algoliaAppId;
    final previousApiKey = _algoliaApiKey;
    final wasSearchActive = _isSearchActive;
    if (appId.isNotEmpty && appId != _algoliaAppId) {
      _algoliaAppId = appId;
      // Neither the previous app's key nor the configured default-app key
      // can be sent to a different Algolia application.
      _algoliaApiKey = appId == _defaultAlgoliaAppId
          ? _configuredAlgoliaSearchKey
          : '';
      _usingConfiguredAlgoliaSearchKey = true;
      _algoliaBrowseApiKey = '';
    }
    if (apiKey.isNotEmpty) {
      _algoliaApiKey = apiKey;
      _usingConfiguredAlgoliaSearchKey = false;
    }
    if (browseKey.isNotEmpty) _algoliaBrowseApiKey = browseKey;
    final searchActive =
        settings['is_search_active'] ?? settings['isSearchActive'];
    if (searchActive != null) {
      _isSearchActive = _flag(searchActive, fallback: true);
    }
    if (_algoliaAppId != previousAppId ||
        _algoliaApiKey != previousApiKey ||
        _isSearchActive != wasSearchActive) {
      invalidateMangaCatalog();
    }
  }

  Future<void> _applyRemoteConstants(Map<String, dynamic> fields) async {
    final settings = _map(fields['search_settings']);
    final settings2 = _map(fields['search_settings2']);
    if (settings.isEmpty) {
      _restoreSavedCatalogSettings();
    } else {
      _loadedSavedCatalogSettings = true;
      _applyCatalogSearchSettings(settings);
    }
    if (settings2.isNotEmpty) {
      _searchSettings2 = Map<String, dynamic>.from(settings2);
    }

    final serverLoadType = _text(fields['load_servers_type']).toLowerCase();
    if (serverLoadType.isNotEmpty) _serverLoadType = serverLoadType;

    final seasons = _map(fields['seasons']);
    final past = _text(seasons['past']);
    final current = _text(seasons['current']);
    final next = _text(seasons['next']);
    if (past.isNotEmpty) _seasonPast = past;
    if (current.isNotEmpty) _seasonCurrent = current;
    if (next.isNotEmpty) _seasonNext = next;

    if (settings.isNotEmpty) {
      await _settings.saveAnimeWitcherSearchSettings(settings);
    }
    if (settings2.isNotEmpty) {
      await _settings.saveAnimeWitcherSearchSettings2(settings2);
    }
  }

  String _searchSettings2AppId(Map<String, dynamic> settings2) {
    return _text(
      settings2['algolia_app_id2'] ??
          settings2['app_id_v3'] ??
          settings2['app_id'] ??
          settings2['application_id'],
    );
  }

  String _searchSettings2ApiKey(Map<String, dynamic> settings2) {
    return _text(
      settings2['algolia_api_key2'] ??
          settings2['api_key'] ??
          settings2['search_api_key'],
    );
  }

  Map<String, String> _algoliaAuthHeaders(String appId, String apiKey) {
    return <String, String>{
      'X-Algolia-Application-Id': appId,
      'X-Algolia-API-Key': apiKey,
      'X-Algolia-Agent': 'Algolia for Android (3.27.0); Android (13)',
      'User-Agent': 'Algolia for Android (3.27.0); Android (13)',
    };
  }

  List<String> _algoliaHosts(String appId) {
    return <String>[
      '$appId-dsn.algolia.net',
      '$appId-1.algolianet.com',
      '$appId-2.algolianet.com',
      '$appId-3.algolianet.com',
    ];
  }

  bool _flag(dynamic raw, {bool fallback = false}) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final normalized = _text(raw).toLowerCase();
    if (normalized == 'true' || normalized == '1' || normalized == 'yes') {
      return true;
    }
    if (normalized == 'false' || normalized == '0' || normalized == 'no') {
      return false;
    }
    return fallback;
  }

  Options _algoliaHttpOptions(Map<String, String> headers) {
    return Options(
      headers: <String, String>{'Accept': 'application/json', ...headers},
      sendTimeout: _algoliaConnectTimeout,
      receiveTimeout: _algoliaReadTimeout,
      connectTimeout: _algoliaConnectTimeout,
      validateStatus: (status) =>
          status != null && status >= 200 && status < 500,
    );
  }

  bool _algoliaStatusOk(int status) => status >= 200 && status < 300;

  bool _algoliaGiveUp(int status) =>
      status >= 400 && status < 500 && status != 429;

  /// GET helper matching Algolia Android SDK host fallback and timeouts.
  Future<Map<String, dynamic>?> _algoliaSdkGet({
    required String appId,
    required String apiKey,
    required String path,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
  }) async {
    if (!_validAlgoliaAppId.hasMatch(appId) || apiKey.trim().isEmpty) {
      return null;
    }
    final headers = _algoliaAuthHeaders(appId, apiKey);
    for (final host in _algoliaHosts(appId)) {
      try {
        final response = await _dio.get<dynamic>(
          'https://$host$path',
          queryParameters: queryParameters,
          cancelToken: cancelToken,
          options: _algoliaHttpOptions(headers),
        );
        final status = response.statusCode ?? 0;
        if (_algoliaStatusOk(status)) {
          final json = _map(response.data);
          return json.isEmpty ? null : json;
        }
        if (_algoliaGiveUp(status)) return null;
      } on DioException catch (error) {
        if (cancelToken != null && CancelToken.isCancel(error)) rethrow;
        continue;
      }
    }
    return null;
  }

  /// POST helper matching Algolia Android SDK host fallback and timeouts.
  Future<Map<String, dynamic>?> _algoliaSdkPost({
    required String appId,
    required String apiKey,
    required String path,
    required Map<String, dynamic> body,
    CancelToken? cancelToken,
  }) async {
    if (!_validAlgoliaAppId.hasMatch(appId) || apiKey.trim().isEmpty) {
      return null;
    }
    final headers = _algoliaAuthHeaders(appId, apiKey);
    for (final host in _algoliaHosts(appId)) {
      try {
        final response = await _dio.post<dynamic>(
          'https://$host$path',
          data: body,
          cancelToken: cancelToken,
          options: _algoliaHttpOptions(headers).copyWith(
            headers: <String, String>{
              'Accept': 'application/json',
              'Content-Type': 'application/json; charset=UTF-8',
              ...headers,
            },
          ),
        );
        final status = response.statusCode ?? 0;
        if (_algoliaStatusOk(status)) {
          final json = _map(response.data);
          return json.isEmpty ? null : json;
        }
        if (_algoliaGiveUp(status)) return null;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error)) rethrow;
        continue;
      }
    }
    return null;
  }

  Map<String, dynamic> _emptyAlgoliaHits() => <String, dynamic>{
    'hits': const <dynamic>[],
    'page': 0,
    'nbPages': 0,
  };

  Map<String, dynamic> _requireAlgoliaHits(
    Map<String, dynamic>? payload, {
    required bool throwOnFailure,
  }) {
    if (payload == null || payload['hits'] is! List) {
      if (throwOnFailure) {
        throw StateError('AnimeWitcher catalog request failed.');
      }
      return _emptyAlgoliaHits();
    }
    return payload;
  }

  Map<String, dynamic> _algoliaParams({
    String query = '',
    int page = 0,
    int hitsPerPage = 30,
    int maxHitsPerPage = 100,
    String filters = '',
    List<String>? attributes,
  }) {
    return <String, dynamic>{
      if (query.isNotEmpty) 'query': query,
      'hitsPerPage': '${hitsPerPage.clamp(1, maxHitsPerPage)}',
      'page': '${page < 0 ? 0 : page}',
      if (attributes != null && attributes.isNotEmpty)
        'attributesToRetrieve': jsonEncode(attributes),
      if (filters.isNotEmpty) 'filters': filters,
    };
  }

  /// APK `Index.browse` = GET `/1/indexes/{index}/browse`.
  Future<Map<String, dynamic>> _algoliaBrowseGet({
    required String index,
    required String appId,
    required String apiKey,
    String query = '',
    int page = 0,
    int hitsPerPage = 100,
    int maxHitsPerPage = 100,
    String filters = '',
    List<String>? attributes,
    bool throwOnFailure = false,
    CancelToken? cancelToken,
  }) async {
    final payload = await _algoliaSdkGet(
      appId: appId,
      apiKey: apiKey,
      path: '/1/indexes/${Uri.encodeComponent(index)}/browse',
      cancelToken: cancelToken,
      queryParameters: _algoliaParams(
        query: query,
        page: page,
        hitsPerPage: hitsPerPage,
        maxHitsPerPage: maxHitsPerPage,
        filters: filters,
        attributes: attributes,
      ),
    );
    return _requireAlgoliaHits(payload, throwOnFailure: throwOnFailure);
  }

  Future<Map<String, dynamic>> _algoliaQuery(
    String index, {
    String query = '',
    int page = 0,
    int hitsPerPage = 30,
    int maxHitsPerPage = 100,
    String filters = '',
    List<String>? attributes,
    String? apiKey,
    CancelToken? cancelToken,
    bool throwOnFailure = false,
    bool highlight = true,
  }) async {
    await _refreshRemoteConstants();
    return _algoliaIndexRequest(
      index: index,
      operation: 'query',
      appId: _algoliaAppId,
      apiKey: apiKey ?? _algoliaApiKey,
      query: query,
      page: page,
      hitsPerPage: hitsPerPage,
      maxHitsPerPage: maxHitsPerPage,
      filters: filters,
      attributes: attributes,
      cancelToken: cancelToken,
      throwOnFailure: throwOnFailure,
      highlight: highlight,
    );
  }

  Future<Map<String, dynamic>> _algoliaIndexRequest({
    required String index,
    required String operation,
    required String appId,
    required String apiKey,
    String query = '',
    int page = 0,
    int hitsPerPage = 30,
    int maxHitsPerPage = 100,
    String filters = '',
    List<String>? attributes,
    CancelToken? cancelToken,
    bool throwOnFailure = false,
    bool highlight = true,
  }) async {
    final params = <String>[];
    void append(String key, Object? value) {
      if (value == null || value.toString().isEmpty) return;
      params.add(
        '${Uri.encodeQueryComponent(key)}='
        '${Uri.encodeQueryComponent(value.toString())}',
      );
    }

    // Algolia Android searchAsync always encodes `query`, including "".
    params.add('query=${Uri.encodeQueryComponent(query)}');
    append('hitsPerPage', hitsPerPage.clamp(1, maxHitsPerPage));
    append('page', page < 0 ? 0 : page);
    if (attributes != null && attributes.isNotEmpty) {
      append('attributesToRetrieve', jsonEncode(attributes));
    }
    if (filters.isNotEmpty) append('filters', filters);
    // Highlighting repeats every matched text field, story included, marked
    // up; a read that shows no matches has no use for it.
    if (!highlight) append('attributesToHighlight', '[]');

    final payload = await _algoliaSdkPost(
      appId: appId,
      apiKey: apiKey,
      path: '/1/indexes/${Uri.encodeComponent(index)}/$operation',
      body: <String, dynamic>{'params': params.join('&')},
      cancelToken: cancelToken,
    );
    return _requireAlgoliaHits(payload, throwOnFailure: throwOnFailure);
  }

  Future<AnimeWitcherSearchServiceSettings> _loadSearchService() async {
    final fields = await _firestoreDocumentFields(
      animeWitcherSearchServicePath,
    );
    return AnimeWitcherSearchServiceSettings.fromFields(fields);
  }

  Future<AnimeWitcherCharacterPage> getCharactersPage({
    int page = 0,
    int hitsPerPage = animeWitcherCharacterBrowseHitsPerPage,
  }) async {
    final settings = await _loadSearchService();
    if (!settings.isSearchActive) {
      throw AnimeWitcherSearchDisabledException(
        settings.errorMessage.isEmpty
            ? 'لا يوجد بيانات'
            : settings.errorMessage,
      );
    }
    if (settings.appId.isEmpty || settings.browseApiKey.isEmpty) {
      throw StateError('AnimeWitcher catalog request failed.');
    }
    final safePage = page < 0 ? 0 : page;
    final payload = await _algoliaBrowseGet(
      index: animeWitcherCharactersAlgoliaIndex,
      appId: settings.appId,
      apiKey: settings.browseApiKey,
      page: safePage,
      hitsPerPage: hitsPerPage,
      maxHitsPerPage: hitsPerPage < 20 ? 20 : hitsPerPage,
      attributes: animeWitcherCharacterAlgoliaAttributes,
      throwOnFailure: true,
    );
    return _characterPageFromAlgolia(payload, requestedPage: safePage);
  }

  Future<AnimeWitcherCharacterPage> searchCharacters(String query) =>
      _searchCharacters(query);

  Future<AnimeWitcherCharacterPage> _searchCharacters(
    String query, {
    CancelToken? cancelToken,
  }) async {
    final text = query.trim();
    if (text.isEmpty) {
      return getCharactersPage();
    }
    // The shared settings request serves independent consumers. Cancel only
    // this typing request, not the configuration load or submitted search.
    await _refreshRemoteConstants();
    if (cancelToken?.cancelError case final cancellation?) {
      throw cancellation;
    }
    if (!_isSearchActive) {
      throw const AnimeWitcherSearchDisabledException('لا يوجد بيانات');
    }
    // A configured fallback key needs the search ACL only. Keep the legacy
    // browse operation for service-supplied credentials.
    final payload = _usingConfiguredAlgoliaSearchKey
        ? await _algoliaIndexRequest(
            index: animeWitcherCharactersAlgoliaIndex,
            operation: 'query',
            appId: _algoliaAppId,
            apiKey: _algoliaApiKey,
            query: text,
            hitsPerPage: animeWitcherCharacterSearchHitsPerPage,
            maxHitsPerPage: animeWitcherCharacterSearchHitsPerPage,
            attributes: animeWitcherCharacterAlgoliaAttributes,
            cancelToken: cancelToken,
            throwOnFailure: true,
          )
        : await _algoliaBrowseGet(
            index: animeWitcherCharactersAlgoliaIndex,
            appId: _algoliaAppId,
            apiKey: _algoliaApiKey,
            query: text,
            page: 0,
            hitsPerPage: animeWitcherCharacterSearchHitsPerPage,
            maxHitsPerPage: animeWitcherCharacterSearchHitsPerPage,
            attributes: animeWitcherCharacterAlgoliaAttributes,
            cancelToken: cancelToken,
            throwOnFailure: true,
          );
    if (cancelToken?.cancelError case final cancellation?) {
      throw cancellation;
    }
    return _characterPageFromAlgolia(payload, requestedPage: 0, isSearch: true);
  }

  Future<List<AnimeWitcherCharacterHit>> getPopularHomeCharacters() async {
    final sections = await _fetchOfficialHomeSections();
    final section = sections
        .where((section) => section.id == 'popular_characters')
        .firstOrNull;
    if (section == null) return const <AnimeWitcherCharacterHit>[];
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      throw const AnimeWitcherSearchDisabledException('لا يوجد بيانات');
    }
    final body = await _algoliaQuery(
      section.indexName,
      query: '',
      hitsPerPage: section.hitsPerPage.clamp(1, _previewSize).toInt(),
      attributes: animeWitcherCharacterAlgoliaAttributes,
      throwOnFailure: true,
    );
    final seen = <String>{};
    final result = _characterPageFromAlgolia(
      body,
      requestedPage: 0,
    ).items.where((character) => seen.add(character.id)).indexed.toList();
    result.sort((a, b) {
      final byLikes = b.$2.likes.compareTo(a.$2.likes);
      return byLikes == 0 ? a.$1.compareTo(b.$1) : byLikes;
    });
    return List<AnimeWitcherCharacterHit>.unmodifiable(
      result.map((rank) => rank.$2),
    );
  }

  @override
  Future<ProviderCharacterPage> getCharacterPage({int page = 0}) async {
    final legacy = await getCharactersPage(page: page);
    return _providerCharacterPage(legacy);
  }

  @override
  Future<ProviderCharacterPage> searchCharacterPage(
    String query, {
    int page = 0,
    CancelToken? cancelToken,
  }) async {
    if (page > 0 && query.trim().isNotEmpty) {
      return ProviderCharacterPage(
        items: const <Actor>[],
        page: page,
        hasMore: false,
      );
    }
    final legacy = query.trim().isEmpty
        ? await getCharactersPage(page: page)
        : cancelToken == null
        ? await searchCharacters(query)
        : await _searchCharacters(query, cancelToken: cancelToken);
    return _providerCharacterPage(legacy);
  }

  ProviderCharacterPage _providerCharacterPage(AnimeWitcherCharacterPage page) {
    return ProviderCharacterPage(
      items: <Actor>[
        for (final character in page.items)
          Actor(
            id: character.id,
            name: character.name,
            image: character.imageUrl,
            likes: character.likes,
          ),
      ],
      page: page.page,
      hasMore: page.hasMore,
    );
  }

  AnimeWitcherCharacterPage _characterPageFromAlgolia(
    Map<String, dynamic> payload, {
    required int requestedPage,
    bool isSearch = false,
  }) {
    final rawHits = _list(payload['hits']);
    final items = rawHits
        .map(AnimeWitcherCharacterHit.fromAlgolia)
        .where((hit) => hit.id.isNotEmpty && hit.name.isNotEmpty)
        .toList(growable: false);
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final page = int.tryParse(_text(payload['page'])) ?? requestedPage;
    final pageSize = isSearch
        ? animeWitcherCharacterSearchHitsPerPage
        : animeWitcherCharacterBrowseHitsPerPage;
    final hasMore = isSearch
        ? false
        : nbPages > 0
        ? page + 1 < nbPages
        : items.length >= pageSize;
    return AnimeWitcherCharacterPage(
      items: items,
      page: page,
      hasMore: hasMore,
    );
  }

  Future<Map<String, dynamic>> _readCharacterDocumentFields(String id) async {
    // Public profile routes for the same canonical character can overlap.
    // Share the source read only, not the mutable projected anime lists.
    // Completed and denied reads remain uncached, as before.
    final pending = _characterDocumentRequests[id];
    if (pending != null) return pending;
    final request = _firestoreDocumentFields(animeWitcherCharactersListPath(id));
    _characterDocumentRequests[id] = request;
    try {
      return await request;
    } finally {
      if (identical(_characterDocumentRequests[id], request)) {
        _characterDocumentRequests.remove(id);
      }
    }
  }

  Future<AnimeWitcherCharacterDocument?> getCharacterDocument(
    String characterId,
  ) async {
    final id = characterId.trim();
    if (id.isEmpty) return null;
    final fields = await _readCharacterDocumentFields(id);
    if (fields.isEmpty) return null;
    final document = AnimeWitcherCharacterDocument.fromFields(id, fields);
    if (document.name.isEmpty) return null;
    return document;
  }

  /// Resolves `characters_list.data.anime[].anime.mal_id` against `anime_list`.
  ///
  /// Live AnimeWitcher rules allow a public `mal_id IN` list (the same path as
  /// Related titles) but deny `EQUAL` and unconstrained collection scans.
  /// Jikan stores those ids as numbers; `anime_list.mal_id` is a string, so
  /// every id is sent as `stringValue`.
  Future<List<AnimeWitcherCharacterShow>> getCharacterAnimes(
    AnimeWitcherCharacterDocument character,
  ) async {
    if (character.animes.isEmpty) {
      return const <AnimeWitcherCharacterShow>[];
    }
    final hitsByMalId = await _animeListHitsByMalIds(
      character.animes.map((reference) => reference.malId),
    );
    final shows = <AnimeWitcherCharacterShow>[];
    final seen = <String>{};
    for (final reference in character.animes) {
      final hit = hitsByMalId[reference.malId];
      if (hit == null) continue;
      final item = _mapHit(hit);
      if (item.title.trim().isEmpty || item.url.trim().isEmpty) continue;
      if (!seen.add(item.url)) continue;
      shows.add(AnimeWitcherCharacterShow(item: item, role: reference.role));
    }
    final visibleUrls = _filterEcchiItems(shows.map((show) => show.item))
        .map((item) => item.url)
        .toSet();
    return shows
        .where((show) => visibleUrls.contains(show.item.url))
        .toList(growable: false);
  }

  /// The catalogue's entries for MyAnimeList ids, in the order given; ids
  /// the catalogue does not carry are left out.
  Future<List<MultimediaItem>> getAnimesByMalIds(List<int> malIds) async {
    final hitsByMalId = await _animeListHitsByMalIds(malIds.map((id) => '$id'));
    final items = <MultimediaItem>[];
    final seen = <String>{};
    for (final id in malIds) {
      final hit = hitsByMalId['$id'];
      if (hit == null) continue;
      final item = _mapHit(hit);
      if (item.title.trim().isEmpty || item.url.trim().isEmpty) continue;
      if (!seen.add(item.url)) continue;
      items.add(item);
    }
    return _filterEcchiItems(items);
  }

  Future<Map<String, Map<String, dynamic>>> _animeListHitsByMalIds(
    Iterable<String> rawIds,
  ) async {
    final ids = <String>[];
    final seen = <String>{};
    for (final raw in rawIds) {
      final id = raw.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      ids.add(id);
    }
    if (ids.isEmpty) return const <String, Map<String, dynamic>>{};

    final hitsByMalId = <String, Map<String, dynamic>>{};
    const batchSize = 10;
    // The batches go out together: one after another, a page of twenty-five
    // ids was three round trips end to end.
    final batches = <List<String>>[
      for (var start = 0; start < ids.length; start += batchSize)
        ids.sublist(
          start,
          start + batchSize > ids.length ? ids.length : start + batchSize,
        ),
    ];
    final results = await Future.wait(<Future<_AnimeListMalIdBatch>>[
      for (final batch in batches) _readAnimeListMalIdBatch(batch),
    ]);
    for (final result in results) {
      for (final entry in result.hits(this).entries) {
        hitsByMalId.putIfAbsent(entry.key, () => entry.value);
      }
    }
    return hitsByMalId;
  }

  Map<String, Map<String, dynamic>> _projectAnimeListMalIdBatch(
    List<dynamic> rows,
  ) {
    final hitsByMalId = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      assert(() {
        _debugMalIdBatchDocumentDecodes++;
        return true;
      }());
      final hit = _firestoreDocumentHit(_map(row)['document']);
      if (hit.isEmpty) continue;
      final malId = _text(hit['mal_id'] ?? hit['malId']);
      final numeric = _malId(hit);
      if (malId.isNotEmpty) {
        hitsByMalId.putIfAbsent(malId, () => hit);
      }
      if (numeric > 0) {
        hitsByMalId.putIfAbsent('$numeric', () => hit);
      }
    }
    return hitsByMalId;
  }

  Future<_AnimeListMalIdBatch> _readAnimeListMalIdBatch(List<String> batch) async {
    // IN is set-based. Preserve the first caller's wire order, but join an
    // identical set regardless of another character/ranking's display order.
    // Keep completed results uncached, as before.
    final key = jsonEncode([...batch]..sort());
    final pending = _animeListMalIdRequests[key];
    if (pending != null) return pending;
    final request = _firestoreRestRunQueryOrThrow(<String, dynamic>{
      // Rankings and character works consume cards and their first-viewport
      // seeds, just like Global Ranking. Keep whole legacy containers, but
      // never fetch unused full-title runtime data for this IN lookup.
      'select': <String, dynamic>{
        'fields': <Map<String, dynamic>>[
          for (final path in _rankingCardFieldPaths)
            <String, dynamic>{'fieldPath': path},
        ],
      },
      'from': const <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': 'anime_list'},
      ],
      'where': <String, dynamic>{
        'fieldFilter': <String, dynamic>{
          'field': const <String, dynamic>{'fieldPath': 'mal_id'},
          'op': 'IN',
          'value': <String, dynamic>{
            'arrayValue': <String, dynamic>{
              'values': <Map<String, dynamic>>[
                for (final id in batch) <String, dynamic>{'stringValue': id},
              ],
            },
          },
        },
      },
    }).then(_AnimeListMalIdBatch.new);
    _animeListMalIdRequests[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_animeListMalIdRequests[key], request)) {
        _animeListMalIdRequests.remove(key);
      }
    }
  }

  Future<List<dynamic>> _firestoreRestRunQueryOrThrow(
    Map<String, dynamic> structuredQuery, {
    String parent = '',
    Duration timeout = _httpTimeout,
    CancelToken? cancelToken,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        _firestoreRunQueryUrl(parent),
        data: <String, dynamic>{'structuredQuery': structuredQuery},
        cancelToken: cancelToken,
        options: _jsonOptions(timeout: timeout),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw StateError('AnimeWitcher catalog request failed.');
      }
      final raw = _list(response.data);
      for (final row in raw) {
        final error = _map(_map(row)['error']);
        if (error.isEmpty) continue;
        final message = _text(error['message']);
        throw StateError(
          message.isEmpty ? 'AnimeWitcher catalog request failed.' : message,
        );
      }
      return raw;
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) rethrow;
      throw StateError('AnimeWitcher catalog request failed.');
    }
  }

  static const List<String> _searchAttributes = <String>[
    'objectID',
    'anime_id',
    'name',
    'english_title',
    'poster_uri',
    'order',
    'path',
    'type',
    'details',
    'tags',
    'mal_id',
    'malId',
    'imdb_rate',
    'imdbRate',
    'imdb_score',
    'imdbScore',
    'rating',
    'dubbed',
    'poster',
    'cover_uri',
    'show_time',
  ];

  static const _nextEpisodeTimeFields = <String>[
    'nextEpTimeInSec',
    'next_ep_time_in_sec',
    'nextEpisodeTime',
    'next_episode_time',
    'nextAiringAt',
    'airingAt',
  ];

  static const _broadcastAttributes = <String>[
    ..._searchAttributes,
    ..._nextEpisodeTimeFields,
  ];

  /// Attributes retrieved by the official Android `Index.browse` coming-soon
  /// drawer (`MainAnimeListFragment` with status "لم يتم بثه بعد").
  static const List<String> _comingSoonBrowseAttributes = <String>[
    'objectID',
    'name',
    'tags',
    'poster_uri',
    'order',
    'path',
    'type',
    'poster',
    'aniList_poster',
    'details',
    'dubbed',
  ];

  static const List<String> _similarAttributes = <String>[
    'objectID',
    'name',
    'poster_uri',
    'order',
    'path',
    'type',
    'poster',
    'tags',
  ];

  static const List<String> _carouselAttributes = <String>[
    'objectID',
    'name',
    'poster_uri',
    'type',
    'poster',
    'details',
    // The featured card needs its exact catalogue IDs and artwork together.
    // Do not wait for a separate title/detail request to resolve ClearLogo.
    ..._featuredMalAliases,
    ..._featuredAniListAliases,
    ..._featuredImdbAliases,
    'imdb_rate',
    'imdbRate',
    'imdb_score',
    'imdbScore',
    'cover_uri',
    'tags',
  ];

  static const _featuredMalAliases = <String>['mal_id', 'malId', 'malID'];
  static const _featuredAniListAliases = <String>[
    'aniList_id', 'anilist_id', 'aniListId', 'anilistId',
  ];
  static const _featuredImdbAliases = <String>['imdb_id', 'imdbId', 'imdbID'];

  static const List<String> _recentAttributes = <String>[
    'filler',
    'note',
    'name',
    'date',
    'doc_ref',
    'episode_id',
    'episode_number',
    'episodeNumber',
    'anime_id',
    'episode_name',
    'title',
    'poster_uri',
    'poster_url_aniList',
    'poster',
    'cover_uri',
    'mal_id',
    'malId',
    'type',
    'tags',
    'thumb_uri',
    'year',
    'dubbed',
    'comments_closed',
    'is_final',
    'isFinal',
    'final',
    'last',
    'is_last',
    'isLast',
  ];

  static const List<String> _newsAttributes = <String>[
    'objectID',
    'date_created',
    'news_link',
    'thumb_link',
    'title',
    'anime_id',
  ];

  String _text(dynamic value) => value == null ? '' : value.toString().trim();

  String _firstText(Map<String, dynamic> source, List<String> keys) {
    for (final key in keys) {
      final value = _text(source[key]);
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  // The News feed only reads its decoded records and timestamps. Reuse typed
  // JSON maps while preserving normalization for legacy payloads.
  DateTime? _newsDate(dynamic raw) {
    // Only objects can supply timestamp fields. Ordinary ISO and numeric
    // timestamps go straight to date parsing without a failed JSON decode.
    final source = raw is Map<String, dynamic>
        ? raw
        : raw is Map || (raw is String && raw.contains('{'))
        ? _map(raw)
        : const <String, dynamic>{};
    dynamic value = source.isEmpty
        ? raw
        : source['_seconds'] ??
              source['seconds'] ??
              source['timestamp'] ??
              source['value'];
    if (value is Map) {
      final nested = _readHitMap(value);
      value =
          nested['_seconds'] ??
          nested['seconds'] ??
          nested['timestamp'] ??
          nested['value'];
    }

    final number = value is num ? value : num.tryParse(_text(value));
    if (number != null) {
      if (!number.isFinite || number.abs() > 8640000000000000) return null;
      var timestamp = number.toInt();
      if (timestamp.abs() < 100000000000) {
        timestamp *= 1000;
      }
      return DateTime.fromMillisecondsSinceEpoch(timestamp);
    }

    final parsed = DateTime.tryParse(_text(value));
    return parsed?.toLocal();
  }

  NewsItem? _newsItem(dynamic raw) {
    final source = _readHitMap(raw);
    final id = _firstText(source, const <String>[
      'objectID',
      'docId',
      'doc_id',
      'id',
    ]);
    final title = _decodeHtml(
      _firstText(source, const <String>[
        'title',
        'title_ar',
        'title_translated',
        'name',
      ]),
    );
    final imageUrl = _firstText(source, const <String>[
      'thumb_link',
      'thumb_uri',
      'thumb_url',
      'image_url',
      'image',
      'poster_uri',
      'cover_uri',
    ]);
    final newsUrl = _firstText(source, const <String>[
      'news_link',
      'newsLink',
      'url',
      'link',
      'path',
    ]);
    final animeId = _firstText(source, const <String>[
      'anime_id',
      'animeId',
      'series_id',
      'seriesId',
    ]);
    final stableId = id.isNotEmpty
        ? id
        : newsUrl.isNotEmpty
        ? newsUrl
        : title;
    if (stableId.isEmpty || title.isEmpty) return null;

    final rawDocRef = _firstText(source, const <String>['doc_ref', 'docRef']);
    return NewsItem(
      id: stableId,
      title: title,
      imageUrl: imageUrl,
      newsUrl: newsUrl.isEmpty ? null : newsUrl,
      animeId: animeId.isEmpty ? null : animeId,
      docRef: rawDocRef.isEmpty ? 'news/$stableId' : rawDocRef,
      publishedAt: _newsDate(source['date_created'] ?? source['date']),
    );
  }

  List<NewsItem> _dedupeNews(List<dynamic> rawHits) {
    final items = <NewsItem>[];
    final seen = <String>{};
    for (final raw in rawHits) {
      final item = _newsItem(raw);
      if (item == null || !seen.add(item.id)) continue;
      items.add(item);
    }
    return items;
  }

  bool _isTruthy(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;

    final normalized = _text(value).toLowerCase();
    return normalized == 'true' ||
        normalized == '1' ||
        normalized == 'yes' ||
        normalized == 'filler' ||
        normalized == 'فلر';
  }

  static final _htmlTag = RegExp(r'<[^>]+>');

  int _debugHtmlDecodeCalls = 0;

  @visibleForTesting
  int get debugHtmlDecodeCalls => _debugHtmlDecodeCalls;

  String _decodeHtml(dynamic value) {
    assert(() {
      _debugHtmlDecodeCalls++;
      return true;
    }());
    final text = _unescape.convert(_text(value));
    return (text.contains('<') ? text.replaceAll(_htmlTag, '') : text).trim();
  }

  String _lastPathSegment(String value) {
    var end = value.length;
    while (end > 0 && value.codeUnitAt(end - 1) == 47) {
      end--;
    }
    if (end == 0) return '';
    final start = value.lastIndexOf('/', end - 1) + 1;
    return value.substring(start, end);
  }

  String _animeIdFromHit(Map<String, dynamic> source) {
    final primary = _firstText(source, const <String>[
      'anime_id',
      'animeId',
      'parent_anime_id',
      'parentAnimeId',
      'series_id',
      'seriesId',
    ]);
    if (primary.isNotEmpty) return primary;

    // A missing/null parent cannot supply any nested alias. Keep the
    // original normalization for every non-null legacy or custom value.
    final rawAnime = source['anime'];
    if (rawAnime != null) {
      final anime = _firstText(_readHitMap(rawAnime), const <String>[
        'anime_id',
        'animeId',
        'id',
        'name',
      ]);
      if (anime.isNotEmpty) return anime;
    }
    final rawSeries = source['series'];
    if (rawSeries != null) {
      final series = _firstText(_readHitMap(rawSeries), const <String>[
        'anime_id',
        'id',
        'name',
      ]);
      if (series.isNotEmpty) return series;
    }

    final docRef = _text(source['doc_ref'] ?? source['docRef']);
    final docId = _lastPathSegment(docRef).trim();
    if (docId.isNotEmpty) return docId;
    return _firstText(source, const <String>['objectID', 'id', 'path']);
  }

  String _makeAnimeUrl(Map<String, dynamic> hit) {
    // Keep one stable URL for an anime regardless of its Algolia index.
    final animeId = _animeIdFromHit(hit);
    return '$_baseUrl/watch/${safeEncodeUriComponent(animeId)}';
  }

  _AnimeRoute _parseAnimeUrl(String url) {
    final source = url.trim();
    final uri = safeTryParseUri(source);
    String animeId = '';
    if (uri != null && uri.pathSegments.isNotEmpty) {
      animeId = uri.pathSegments.last;
    }
    Map<String, dynamic> hit = <String, dynamic>{};
    final raw = uri?.queryParameters['aw_data'];
    if (raw != null && raw.isNotEmpty) {
      // Uri.queryParameters already percent-decodes once. Prefer the decoded
      // value directly and only use the safe decoder as a legacy fallback for
      // old URLs that embedded an additional encoded payload.
      try {
        hit = _map(jsonDecode(raw));
      } catch (_) {
        try {
          hit = _map(jsonDecode(safeDecodeUriComponent(raw)));
        } catch (_) {}
      }
    }
    return _AnimeRoute(animeId: animeId, hit: hit);
  }

  /// AniList artwork stored on the recent index. APK treats this as medium:
  /// never prefer it over `poster.large` when high-quality posters are on,
  /// and never use it instead of `poster_uri` when they are off.
  String _aniListPosterFromHit(Map<String, dynamic> source) {
    return _firstText(source, const <String>[
      'poster_url_aniList',
      'posterUrlAniList',
    ]);
  }

  /// Picks the first artwork URL that is worth trying.
  ///
  /// Candidate order is the catalog's preference, except that MyAnimeList
  /// URLs drop to the back when that CDN is unreachable — otherwise every
  /// poster resolves to a URL that simply never loads.
  ///
  /// [lastResort] holds artwork of a different shape, such as the wide cover
  /// standing in for a missing poster. Those are only ever reached once the
  /// real candidates are exhausted: promoting one because it happens to sit
  /// on a reachable host puts the wrong image on the card.
  String _pickArtwork(
    List<dynamic> candidates, {
    List<dynamic> lastResort = const <dynamic>[],
  }) {
    final preferAlternate = malArtworkUnreachable.value;
    String first(Iterable<dynamic> alternatives) {
      var firstMal = '';
      for (final raw in alternatives) {
        final url = _text(raw);
        if (url.isEmpty) continue;
        if (!preferAlternate || !isMalArtworkUrl(url)) return url;
        if (firstMal.isEmpty) firstMal = url;
      }
      return firstMal;
    }

    final url = first(candidates);
    return url.isEmpty ? first(lastResort) : url;
  }

  String _highestQualityPosterFromHit(
    Map<String, dynamic> source, {
    Map<String, dynamic>? poster,
  }) {
    final fields = poster ?? _readHitMap(source['poster']);
    return _pickArtwork(
      <dynamic>[
        for (final key in _largePosterKeys) fields[key],
        _aniListPosterFromHit(source),
        source['poster_uri'],
        fields['medium'],
      ],
      lastResort: <dynamic>[source['cover_uri']],
    );
  }

  String _nativePosterFromHit(
    Map<String, dynamic> source,
    Map<String, dynamic> poster,
  ) {
    // Same native fields already delivered in the catalogue hit, excluding
    // AniList enrichment and never promoting a landscape cover to a poster.
    return _pickArtwork(<dynamic>[
      for (final key in _largePosterKeys)
        nativeAnimeArtworkUrl(_text(poster[key])),
      nativeAnimeArtworkUrl(_text(source['poster_uri'])),
      nativeAnimeArtworkUrl(_text(poster['medium'])),
    ]);
  }

  String _posterFromHit(Map<String, dynamic> source) {
    if (_useHighQualityPosters) return _highestQualityPosterFromHit(source);
    return _standardPosterFromHit(source, _readHitMap(source['poster']));
  }

  String _standardPosterFromHit(
    Map<String, dynamic> source,
    Map<String, dynamic> poster,
  ) {
    // Catalog cards keep the lighter artwork when the setting is off.
    // AniList sits below poster.large and never precedes poster_uri.
    return _pickArtwork(
      <dynamic>[
        source['poster_uri'],
        poster['medium'],
        poster['large'],
        _aniListPosterFromHit(source),
      ],
      lastResort: <dynamic>[source['cover_uri']],
    );
  }

  /// The wide cover art, and nothing else. [_coverFromHit] falls back to a
  /// poster when there is no cover, which is right where a picture is needed
  /// at any shape but wrong for the hero, whose whole problem is being handed
  /// a poster to draw wide.
  String _bannerFromHit(Map<String, dynamic> source) {
    // The hero draws this the full width of the window, so it asks the CDN
    // for the size the image was uploaded at rather than the thumbnail-sized
    // rendition the catalog's own URL requests.
    final cover = _text(source['cover_uri']);
    return cover.isEmpty
        ? cover
        : storyblokAtStoredWidth(cover, maxWidth: storyblokBannerWidth);
  }

  String _coverFromHit(Map<String, dynamic> source) {
    final poster = _map(source['poster']);
    return _pickArtwork(<dynamic>[
      source['cover_uri'],
      poster['large'],
      source['poster_uri'],
    ]);
  }

  bool _isMovieType(dynamic raw) {
    final value = _text(raw).trim().toLowerCase();
    return value.contains('فيلم') ||
        value.contains('فلم') ||
        value == 'movie' ||
        value == 'film' ||
        value.contains('movie');
  }

  String? _catalogTypeFromHit(
    Map<String, dynamic> source, [
    Map<String, dynamic>? hitDetails,
  ]) {
    final details = hitDetails ?? _readHitMap(source['details']);
    final raw = _text(source['type'] ?? details['type']);
    return raw.isEmpty ? null : raw;
  }

  bool _isDubbedHit(
    Map<String, dynamic> source, [
    Map<String, dynamic>? hitDetails,
  ]) {
    final details = hitDetails ?? _readHitMap(source['details']);
    final raw = source['dubbed'] ?? details['dubbed'];
    if (raw == true || raw == 1) return true;
    final value = _text(raw).toLowerCase();
    return value == 'true' ||
        value == '1' ||
        value.contains('مدبلج') ||
        value.contains('dub');
  }

  static final _finishedStatus = RegExp(
    r'مكتمل|منتهي|finished|completed',
    caseSensitive: false,
  );
  static final _upcomingStatus = RegExp(
    r'قادم|لم يعرض|لم يتم عرضه|لم يتم بثه بعد|لم يبث|upcoming|not yet',
    caseSensitive: false,
  );

  ShowStatus _statusFromHit(
    Map<String, dynamic> source, [
    Map<String, dynamic>? hitDetails,
  ]) {
    final details = hitDetails ?? _readHitMap(source['details']);
    final raw = _text(
      details['state'] ??
          details['status'] ??
          source['state'] ??
          source['status'],
    ).toLowerCase();
    if (_finishedStatus.hasMatch(raw)) return ShowStatus.completed;
    if (_upcomingStatus.hasMatch(raw)) return ShowStatus.upcoming;
    return ShowStatus.ongoing;
  }

  static final _catalogYear = RegExp(r'\b(19|20)\d{2}\b');
  static final _catalogDigits = RegExp(r'\d+');

  int? _yearFromHit(
    Map<String, dynamic> source, [
    Map<String, dynamic>? hitDetails,
  ]) {
    final details = hitDetails ?? _readHitMap(source['details']);
    final match = _catalogYear.firstMatch(
      _text(details['year'] ?? source['year']),
    );
    return match == null ? null : int.tryParse(match.group(0)!);
  }

  List<String> _stringList(dynamic raw) {
    final values = _list(raw);
    if (values.isEmpty) return const <String>[];
    final textValues = <String>{};
    for (final value in values) {
      final text = _text(value);
      if (text.isNotEmpty) textValues.add(text);
    }
    return textValues.toList(growable: false);
  }

  int _malId(Map<String, dynamic> source, [Map<String, dynamic>? hitDetails]) {
    final details = hitDetails ?? _readHitMap(source['details']);
    final raw =
        source['mal_id'] ??
        source['malId'] ??
        source['malID'] ??
        details['mal_id'] ??
        details['malId'] ??
        details['malID'];
    final match = _catalogDigits.firstMatch(_text(raw));
    return match == null ? 0 : (int.tryParse(match.group(0)!) ?? 0);
  }

  // The home carousel's direct identity must be exact, unlike the permissive
  // legacy card ID parser used elsewhere. Do not select one of conflicting
  // aliases or read an incidental number from a malformed ID.
  static final _featuredDecimal = RegExp(r'^\d{1,10}$');
  static final _featuredImdb = RegExp(r'^tt[0-9]{7,10}$');

  ({int? malId, int? aniListId, String? imdbId}) _featuredIds(
    Map<String, dynamic> source,
    Map<String, dynamic> details,
  ) {
    var ambiguous = false;
    T? read<T>(List<String> aliases, T? Function(String) parse) {
      T? found;
      for (final fields in [source, details]) {
        for (final alias in aliases) {
          final raw = _text(fields[alias]);
          if (raw.isEmpty || raw == '0') continue;
          final value = parse(raw);
          if (value == null || (found != null && found != value)) {
            ambiguous = true;
          } else {
            found = value;
          }
        }
      }
      return found;
    }
    int? decimal(String raw) {
      final id = _featuredDecimal.hasMatch(raw) ? int.tryParse(raw) : null;
      return id != null && id > 0 && id <= 2147483647 ? id : null;
    }
    final malId = read<int>(_featuredMalAliases, decimal);
    final anilistId = read<int>(_featuredAniListAliases, decimal);
    final imdbId = read<String>(_featuredImdbAliases, (raw) {
      if (!_featuredImdb.hasMatch(raw)) return null;
      final id = int.tryParse(raw.substring(2));
      return id != null && id > 0 && id <= 0xffffffff &&
              raw == 'tt${id.toString().padLeft(7, '0')}'
          ? raw
          : null;
    });
    return ambiguous
        ? (malId: null, aniListId: null, imdbId: null)
        : (malId: malId, aniListId: anilistId, imdbId: imdbId);
  }

  MultimediaItem _mapHit(
    Map<String, dynamic> source, {
    bool recent = false,
    bool includeBroadcastAiring = false,
    bool featured = false,
    String? url,
    List<String>? tags,
  }) {
    final title = _text(
      source['name'] ?? source['english_title'] ?? source['objectID'],
    );
    final story = _decodeHtml(source['story'] ?? source['description']);
    String description = story;
    String? episodeBadge;
    if (recent) {
      final episodeName =
          (source['episode_name'] ?? source['episodeName'])?.toString() ?? '';
      // Latest-episodes posters show the server label as-is: الفيلم, حلقة 5,
      // حلقة 12 والأخيرة, مترجم, مدبلج, …
      episodeBadge = latestEpisodesPosterBadge(episodeName);

      final creativeTitle = realEpisodeTitle(episodeName);
      if (creativeTitle.isNotEmpty) {
        description = story.isEmpty ? creativeTitle : '$creativeTitle • $story';
      }
    }

    // Catalog cards carried no ids at all, so anything opened straight from
    // a list reached the player and the artwork layer without a MyAnimeList
    // id to look anything up with.
    final hitSync = <String, String>{};
    final hitDetails = _readHitMap(source['details']);
    final hitRating = _readHitMap(source['rating']);
    void putHitSync(String key, dynamic raw) {
      final value = _text(raw);
      if (value.isNotEmpty) hitSync[key] = value;
    }

    // Keep the same source priority used by the details screen available on
    // catalog cards without another HTTP request: MAL -> IMDb -> AnimeWitcher.
    putHitSync('awMalScore', hitDetails['mal_mean'] ?? hitDetails['mal_score']);
    putHitSync(
      'awImdbScore',
      hitDetails['imdb_rate'] ??
          hitDetails['imdbRate'] ??
          hitDetails['imdb_score'] ??
          hitDetails['imdbScore'] ??
          hitRating['imdb_rate'] ??
          hitRating['imdbRate'] ??
          hitRating['imdb_score'] ??
          hitRating['imdbScore'] ??
          source['imdb_rate'] ??
          source['imdbRate'] ??
          source['imdb_score'] ??
          source['imdbScore'],
    );
    putHitSync('awScore', hitRating['rate']);

    // First-view metadata already present on a catalogue hit is real
    // evidence: make it available immediately even if its story/cover still
    // needs a masked preview read. The authoritative detail fetch is unchanged.
    putHitSync('awType', source['type'] ?? hitDetails['type']);
    putHitSync(
      'awState',
      hitDetails['state'] ??
          hitDetails['status'] ??
          source['state'] ??
          source['status'],
    );
    putHitSync('awSeason', hitDetails['season']);
    putHitSync(
      'awSeasonName',
      hitDetails['season_name'] ?? hitDetails['seasonName'],
    );
    putHitSync('awYear', hitDetails['year'] ?? source['year']);
    putHitSync('awEpisodes', hitDetails['eps_num'] ?? hitDetails['episodes']);
    putHitSync('awSource', hitDetails['source'] ?? source['source']);
    putHitSync('awDuration', source['duration'] ?? hitDetails['duration']);
    final age = _text(
      hitDetails['age'] ??
          hitDetails['age_rating'] ??
          hitDetails['content_rating'],
    );
    putHitSync('awAge', age);

    final featuredIds = featured ? _featuredIds(source, hitDetails) : null;
    final hitMalId = featured
        ? featuredIds?.malId ?? 0
        : _malId(source, hitDetails);
    if (hitMalId > 0) {
      hitSync['malId'] = '$hitMalId';
      hitSync['mal_id'] = '$hitMalId';
    }
    // The catalog search index carries no MyAnimeList id, so a card built
    // from it has only a name to identify the anime by. The Arabic name is a
    // transliteration and matches poorly; the English one the catalog stores
    // alongside it is what other services actually know the anime as.
    final hitEnglishTitle = _firstText(hitDetails, const <String>[
      'english_title',
      'englishTitle',
      'en_title',
    ]);
    if (hitEnglishTitle.isNotEmpty) {
      hitSync['englishTitle'] = hitEnglishTitle;
    }
    final hitAniListId = featured
        ? featuredIds?.aniListId?.toString() ?? ''
        : _firstText(source, const <String>[
            'aniList_id', 'anilist_id', 'aniListId', 'anilistId',
          ]);
    if (hitAniListId.isNotEmpty) {
      hitSync['anilist'] = hitAniListId;
      hitSync['anilistId'] = hitAniListId;
      hitSync['anilist_id'] = hitAniListId;
    }
    final hitImdbId = featuredIds?.imdbId;
    if (hitImdbId != null) {
      hitSync['imdbId'] = hitImdbId;
      hitSync['imdb_id'] = hitImdbId;
      hitSync['awImdbId'] = hitImdbId;
      if (featuredIds?.malId != null || featuredIds?.aniListId != null) {
        hitSync[nativeAnimeImdbSyncKey] = hitImdbId;
      }
    }

    final poster = _readHitMap(source['poster']);
    final fullPoster = _highestQualityPosterFromHit(source, poster: poster);
    final nativeBanner = _bannerFromHit(source);
    hitSync[nativeAnimePosterSyncKey] = _nativePosterFromHit(source, poster);
    hitSync[nativeAnimeBannerSyncKey] = nativeAnimeArtworkUrl(nativeBanner) ?? '';
    final status = _statusFromHit(source, hitDetails);
    final item = MultimediaItem(
      title: title.isEmpty ? 'AnimeWitcher' : title,
      url: url ?? _makeAnimeUrl(source),
      syncData: hitSync.isEmpty ? null : hitSync,
      posterUrl: _useHighQualityPosters
          ? fullPoster
          : _standardPosterFromHit(source, poster),
      fullPosterUrl: fullPoster,
      // The hero shows this wide, and a poster stretched to that shape is
      // both cropped to a sliver and blown up past its resolution. The
      // catalog's cover art is the banner-shaped image meant for it.
      bannerUrl: nativeBanner,
      description: description.isEmpty ? null : description,
      contentType: _isMovieType(source['type'])
          ? MultimediaContentType.movie
          : MultimediaContentType.anime,
      provider: packageName,
      year: _yearFromHit(source, hitDetails),
      contentRating: age.isEmpty ? null : age,
      status: status,
      tags: tags ?? _stringList(source['tags']),
      source: 'AnimeWitcher Native',
      imdbId: hitImdbId,
      episodeBadge: episodeBadge,
      catalogEpisodeNumber: recent
          ? _catalogEpisodeNumber(source, episodeBadge)
          : null,
      nextAiring: includeBroadcastAiring && status != ShowStatus.completed
          ? _broadcastAiringFromHit(source, hitDetails)
          : null,
      catalogType: _catalogTypeFromHit(source, hitDetails),
      publishedAt: recent
          ? _newsDate(source['date'] ?? source['created_at'])
          : null,
      isDubbed: _isDubbedHit(source, hitDetails),
    );
    if (!recent) _detailsSeedCache.rememberCatalogHit(this, item, source);
    return item;
  }

  static const List<String> _largePosterKeys = <String>[
    'original',
    'full',
    'extraLarge',
    'extra_large',
    'extralarge',
    'xlarge',
    'large',
  ];

  static const List<String> _posterFieldPaths = <String>[
    'poster',
    'poster_uri',
    'cover_uri',
  ];

  bool _hasLargePoster(Map<String, dynamic> hit) {
    final poster = _map(hit['poster']);
    for (final key in _largePosterKeys) {
      if (_text(poster[key]).isNotEmpty) return true;
    }
    return false;
  }

  Map<String, dynamic>? _cachedPosterFields(String animeId) {
    final document = _animeDocumentCache[animeId];
    if (document != null && _hasLargePoster(document)) return document;
    final cached = _posterFieldsCache[animeId];
    if (cached == null) return null;
    if (_posterFieldsExpiresAt[animeId]?.isAfter(DateTime.now()) != true) {
      _posterFieldsCache.remove(animeId);
      _posterFieldsExpiresAt.remove(animeId);
      return null;
    }
    return cached;
  }

  int _debugRecentPosterApplications = 0;

  @visibleForTesting
  int get debugRecentPosterApplications => _debugRecentPosterApplications;

  void _applyPosterFields(
    Map<String, dynamic> hit,
    Map<String, dynamic> fields,
  ) {
    assert(() {
      _debugRecentPosterApplications++;
      return true;
    }());
    final poster = _map(fields['poster']);
    if (poster.isNotEmpty) {
      hit['poster'] = <String, dynamic>{..._map(hit['poster']), ...poster};
    }
    for (final key in const <String>['poster_uri', 'cover_uri']) {
      final value = _text(fields[key]);
      if (value.isNotEmpty && _text(hit[key]).isEmpty) hit[key] = value;
    }
  }

  /// Reads the poster fields of several `anime_list` documents in one call.
  ///
  /// The field mask keeps the response tiny, so this stays cheap enough to run
  /// for a whole page of cards.
  Future<Map<String, Map<String, dynamic>?>> _fetchPosterFields(
    List<String> animeIds,
  ) async {
    if (animeIds.isEmpty) return const <String, Map<String, dynamic>?>{};
    final expected = {
      for (final id in animeIds) _firestoreDocumentName('anime_list/$id'): id,
    };
    final response = await _dio.post<dynamic>(
      _firestoreBatchGetUrl(),
      data: <String, dynamic>{
        'documents': expected.keys.toList(growable: false),
        'mask': const <String, dynamic>{'fieldPaths': _posterFieldPaths},
      },
      options: _firestoreStreamOptions(timeout: _serverTimeout),
    );
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw StateError('AnimeWitcher poster batch failed.');
    }
    return _firestoreBatchFields(response.data, expected);
  }

  /// Series id used to hydrate `anime_list` posters.
  ///
  /// The recent Algolia index stores the episode document on `objectID` /
  /// `doc_ref`. The APK puts the series id on `anime_id`; using objectID here
  /// would batchGet the wrong document.
  String _seriesIdForPosterFill(Map<String, dynamic> source) {
    final fromAnimeId = _text(source['anime_id'] ?? source['animeId']);
    if (fromAnimeId.isNotEmpty) return fromAnimeId;
    final parent = _text(source['parent_anime_id'] ?? source['parentAnimeId']);
    if (parent.isNotEmpty) return parent;
    final anime = _map(source['anime']);
    final nested = _text(
      anime['anime_id'] ?? anime['animeId'] ?? anime['id'] ?? anime['name'],
    );
    if (nested.isNotEmpty) return nested;
    final series = _map(source['series']);
    return _text(series['anime_id'] ?? series['id'] ?? series['name']);
  }

  /// Gives recent/latest-episode hits the poster the details page would show.
  ///
  /// The recent Algolia index often stores only the small `poster_uri` (and
  /// optional `poster_url_aniList`). Masked `anime_list` batch reads are shared
  /// and cached per title, and skipped when the hits already carry
  /// `poster.large` — fills cards at full quality. Search/catalog indexes
  /// already include `poster.large`, so they must not call this.
  Future<void> _fillLargePosters(
    List<Map<String, dynamic>> hits, {
    required Set<Map<String, dynamic>> retainedRows,
  }) async {
    final pending = <String, List<Map<String, dynamic>>>{};
    for (final hit in hits) {
      if (_hasLargePoster(hit)) continue;
      final animeId = _seriesIdForPosterFill(hit);
      if (animeId.isEmpty) continue;
      final cached = _cachedPosterFields(animeId);
      if (cached != null) {
        if (retainedRows.contains(hit)) _applyPosterFields(hit, cached);
        continue;
      }
      // Preserve the exact read/cache population even for an ID that
      // appears only in discarded duplicate episodes. Only its eventual
      // card mutation can be omitted.
      final group = pending.putIfAbsent(animeId, () => <Map<String, dynamic>>[]);
      if (retainedRows.contains(hit)) group.add(hit);
    }
    if (pending.isEmpty) return;

    final reads = <String, Future<Map<String, dynamic>?>>{};
    final newReads = <String, Completer<Map<String, dynamic>?>>{};
    for (final id in pending.keys) {
      final active = _posterFieldsRequests[id];
      if (active != null) {
        reads[id] = active;
        continue;
      }
      final ready = Completer<Map<String, dynamic>?>();
      newReads[id] = ready;
      reads[id] = _posterFieldsRequests[id] = ready.future;
    }

    if (newReads.isNotEmpty) {
      // Reserve each public catalogue ID before starting async work. Another
      // Recent rail/page joins only matching IDs, not every batch in this page.
      final ids = newReads.keys.toList(growable: false);
      final chunks = <List<String>>[
        for (var start = 0; start < ids.length; start += _posterBatchSize)
          ids.sublist(
            start,
            (start + _posterBatchSize).clamp(0, ids.length).toInt(),
          ),
      ];
      await BoundedBatchScheduler.mapOrdered<
        List<String>,
        Map<String, Map<String, dynamic>?>?
      >(
        chunks,
        maxConcurrent: _homeSectionConcurrency,
        mapper: (chunk) async {
          Map<String, Map<String, dynamic>?>? fetched;
          try {
            fetched = await _fetchPosterFields(chunk);
          } catch (error) {
            if (kDebugMode) {
              debugPrint(
                '[AnimeWitcher] Poster batch failed (${chunk.length} ids): $error',
              );
            }
          }
          final expiresAt = DateTime.now().add(_posterFieldsTtl);
          for (final id in chunk) {
            final ready = newReads[id]!;
            // null = unresolved (failed/omitted); {} = confirmed missing.
            final fields = fetched?.containsKey(id) == true
                ? fetched![id] ?? const <String, dynamic>{}
                : null;
            if (identical(_posterFieldsRequests[id], ready.future)) {
              if (fields != null) {
                _posterFieldsCache[id] = fields;
                _posterFieldsExpiresAt[id] = expiresAt;
              }
              _posterFieldsRequests.remove(id);
            }
            // A waiting smaller page need not wait for unrelated later chunks.
            ready.complete(fields);
          }
          return fetched;
        },
      );
    }

    final results = await Future.wait(reads.values);
    for (final (index, id) in reads.keys.indexed) {
      final fields = results[index];
      if (fields == null || fields.isEmpty) continue;
      for (final hit in pending[id]!) {
        _applyPosterFields(hit, fields);
      }
    }
  }

  Future<List<MultimediaItem>> _dedupeHits(
    Iterable<dynamic> hits, {
    bool recent = false,
    bool applyEcchiFilter = true,
    bool includeBroadcastAiring = false,
    bool featured = false,
  }) async {
    Map<String, Map<String, dynamic>>? retained;
    if (recent && _useHighQualityPosters) {
      // Enrichment writes fresh poster fields. Don't mutate transport or
      // cached rows that may be reused under another artwork setting.
      final editable = hits.map(_map).where((hit) => hit.isNotEmpty).toList();
      final firstByUrl = <String, Map<String, dynamic>>{};
      for (final hit in editable) {
        // Hydration changes only poster/cover fields, never route identity
        // or tags. Remember the exact first row before applying artwork.
        firstByUrl.putIfAbsent(_makeAnimeUrl(hit), () => hit);
      }
      await _fillLargePosters(
        editable,
        retainedRows: Set<Map<String, dynamic>>.identity()
          ..addAll(firstByUrl.values),
      );
      retained = firstByUrl;
    }
    // Sample the live preference after hydration, exactly as before. A first
    // row filtered by this preference still owns its URL; a later duplicate
    // must not bypass it.
    final hideEcchi = applyEcchiFilter && hidesEcchiInDiscovery;
    final ecchiMemo = hideEcchi ? <String, bool>{} : null;
    final output = <MultimediaItem>[];
    void append(Map<String, dynamic> hit, String url) {
      final tags = _stringList(hit['tags']);
      if (hideEcchi && _containsEcchiTag(tags, memo: ecchiMemo)) return;
      output.add(
        _mapHit(
          hit,
          recent: recent,
          includeBroadcastAiring: includeBroadcastAiring,
          featured: featured,
          url: url,
          tags: tags,
        ),
      );
    }
    if (retained != null) {
      for (final entry in retained.entries) {
        append(entry.value, entry.key);
      }
    } else {
      final seen = <String>{};
      for (final raw in hits) {
        final hit = _readHitMap(raw);
        if (hit.isEmpty) continue;
        final url = _makeAnimeUrl(hit);
        if (!seen.add(url)) continue;
        append(hit, url);
      }
    }
    return applyEcchiFilter ? output.toList(growable: false) : output;
  }

  /// Applies the account-level content preference only to discovery results.
  /// A precise tag match is intentional: title/description matching would
  /// hide unrelated anime and `isAdult` is broader than AnimeWitcher's ecchi
  /// category.
  List<MultimediaItem> _filterEcchiItems(Iterable<MultimediaItem> items) {
    if (!hidesEcchiInDiscovery) return items.toList(growable: false);
    final ecchiMemo = <String, bool>{};
    return items
        .where((item) => !_containsEcchiTag(
          item.tags ?? const <String>[], memo: ecchiMemo,
        ))
        .toList(growable: false);
  }

  static final _catalogTagSeparator = RegExp(r'[,|/]+');
  static final _arabicDiacritics = RegExp(r'[\u064B-\u065F\u0670]');
  static final _tagWhitespace = RegExp(r'[\s_-]+');

  bool _containsEcchiTag(Iterable<String> tags, {Map<String, bool>? memo}) {
    for (final tag in tags) {
      // This memo belongs only to one filtering pass. Exact labels share
      // classification; rare/long labels still use the original parser.
      if (memo != null && tag.length <= 256) {
        var contains = memo[tag];
        if (contains == null) {
          contains = _rawTagContainsEcchi(tag);
          if (memo.length < 128) memo[tag] = contains;
        }
        if (contains) return true;
      } else if (_rawTagContainsEcchi(tag)) {
        return true;
      }
    }
    return false;
  }

  bool _rawTagContainsEcchi(String tag) {
    for (final part in tag.split(_catalogTagSeparator)) {
      if (_isEcchiTag(part)) return true;
    }
    return false;
  }

  bool _isEcchiTag(String value) {
    final normalized = value
        .trim()
        .toLowerCase()
        .replaceAll(_arabicDiacritics, '')
        .replaceAll('إ', 'ا')
        .replaceAll('أ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll(_tagWhitespace, '');
    return normalized == 'ecchi' || normalized == 'ايتشي';
  }

  String _quotedFilterValue(String value) => jsonEncode(value);

  String _filterGroup(String field, Iterable<String> values, String joiner) {
    final clean = values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (clean.isEmpty) return '';
    final pieces = clean
        .map((value) => '$field:${_quotedFilterValue(value)}')
        .toList();
    if (pieces.length == 1) return pieces.first;
    return '(${pieces.join(' $joiner ')})';
  }

  String _seasonFilter(ProviderSearchFilters filters) {
    final seasons = filters.seasons
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (seasons.isEmpty) return '';

    final selectedYears = filters.years
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (selectedYears.isEmpty) {
      // The UI blocks this state. Keep a defensive no-match filter for any
      // persisted/programmatic filter that selects a season without a year.
      return _filterGroup('details.season', const <String>[
        '__season_requires_year__',
      ], 'OR');
    }

    final values = <String>[
      for (final season in seasons)
        for (final year in selectedYears) '$season عام $year',
    ];
    return _filterGroup('details.season', values, 'OR');
  }

  String _buildFilters(ProviderSearchFilters filters) {
    final hasSeason = filters.seasons.any((value) => value.trim().isNotEmpty);
    return <String>[
      _filterGroup('details.state', filters.statuses, 'OR'),
      _filterGroup('type', filters.types, 'OR'),
      _filterGroup('details.age', filters.ageRatings, 'OR'),
      if (!hasSeason) _filterGroup('details.year', filters.years, 'OR'),
      _seasonFilter(filters),
      _filterGroup('details.studio', filters.studios, 'OR'),
      _filterGroup('tags', filters.genres, 'AND'),
    ].where((value) => value.isNotEmpty).join(' AND ');
  }

  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() async {
    final years = <String>[
      for (var year = 2028; year >= 1961; year--) year.toString(),
    ];
    return ProviderSearchFilterOptions(
      statuses: const <String>['لم يتم بثه بعد', 'مستمر', 'مكتمل'],
      types: const <String>['مسلسل', 'اونا', 'اوفا', 'فيلم', 'خاصة'],
      ageRatings: const <String>['+17', '+13', 'لجميع الأعمار'],
      years: years,
      seasons: const <String>['شتاء', 'ربيع', 'صيف', 'خريف'],
      studios: animeWitcherStudioFilterValues,
      genres: const <String>[
        'اكشن',
        'مغامرات',
        'دراما',
        'كوميدي',
        'خيال',
        'اعادة بعث',
        'عالم مختلف',
        'سينين',
        'شوجو',
        'شونين',
        'رعب',
        'غموض',
        'رومانسي',
        'خيال علمي',
        'شريحة من الحياة',
        'رياضي',
        'خارق للطبيعة',
        'تشويق',
        'ايتشي',
        'سيارات',
        'شياطين',
        'لعبة',
        'حريم',
        'تاريخي',
        'فنون قتالية',
        'ميكا',
        'عسكري',
        'موسيقي',
        'طعام',
        'بنات كيوت',
        'رياضات قتالية',
        'محاكاة ساخرة',
        'بوليسي',
        'نفسي',
        'اثارة شغب',
        'راحة نفسية',
        'تحول جنسي سحري',
        'جريمة منظمة',
        'العاب خطيرة',
        'تحقيق',
        'دموي',
        'ايدول',
        'اساطير',
        'سباق',
        'لعبة استراتيجية',
        'فنون بصرية',
        'سفر عبر الزمن',
        'نجاة',
        'ساموراي',
        'مدرسي',
        'مكان عمل',
        'فضاء',
        'قوة خارقة',
        'مصاصي دماء',
        'جوسي',
        'اطفال',
      ],
    );
  }

  @override
  bool get supportsSeasons => true;
  @override
  bool get supportsBroadcastSchedule => true;

  AnimeWitcherSeasonConfig _fallbackSeasonConfig() {
    const names = <String>['شتاء', 'ربيع', 'صيف', 'خريف'];
    final now = DateTime.now();
    final currentIndex = ((now.month - 1) ~/ 3).clamp(0, 3).toInt();

    String valueFor(int index, int year) => '${names[index]} عام $year';

    final previousIndex = (currentIndex + 3) % 4;
    final nextIndex = (currentIndex + 1) % 4;
    final previousYear = currentIndex == 0 ? now.year - 1 : now.year;
    final nextYear = currentIndex == 3 ? now.year + 1 : now.year;
    return AnimeWitcherSeasonConfig(
      past: valueFor(previousIndex, previousYear),
      current: valueFor(currentIndex, now.year),
      next: valueFor(nextIndex, nextYear),
    );
  }

  Future<AnimeWitcherSeasonConfig> getSeasonConfig() async {
    await _refreshRemoteConstants();
    final fallback = _fallbackSeasonConfig();
    return AnimeWitcherSeasonConfig(
      past: _seasonPast.isEmpty ? fallback.past : _seasonPast,
      current: _seasonCurrent.isEmpty ? fallback.current : _seasonCurrent,
      next: _seasonNext.isEmpty ? fallback.next : _seasonNext,
    );
  }

  Future<List<String>> getAllSeasons({bool refresh = false}) async {
    final now = DateTime.now();
    if (refresh) {
      // A force starts an independent read. Callers already attached to the
      // older ordinary read keep it; new callers cannot join across the force.
      _allSeasonsRequest = null;
      return _loadAllSeasons(now);
    }
    final cached = _allSeasonsCache;
    if (cached != null && _allSeasonsExpiresAt.isAfter(now)) {
      return cached;
    }
    final pending = _allSeasonsRequest;
    if (pending != null) return pending;

    final request = _loadAllSeasons(now);
    _allSeasonsRequest = request;
    try {
      return await request;
    } finally {
      if (identical(_allSeasonsRequest, request)) _allSeasonsRequest = null;
    }
  }

  Future<List<String>> _loadAllSeasons(DateTime now) async {
    final fields = await _firestoreDocumentFields('Settings/all_seasons');
    final values = List<String>.unmodifiable(
      _list(fields['all_seasons'])
          .map<String>(_text)
          .where((value) => value.isNotEmpty)
          .toSet(),
    );
    if (values.isNotEmpty) {
      _allSeasonsCache = values;
      _allSeasonsExpiresAt = now.add(_remoteConstantsTtl);
    }
    return values;
  }

  Future<ProviderMediaPage> getSeasonPage(
    String season, {
    int offset = 0,
    int limit = 30,
  }) async {
    final value = season.trim();
    final safeOffset = offset < 0 ? 0 : offset;
    if (value.isEmpty) {
      return ProviderMediaPage(
        items: const <MultimediaItem>[],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }

    await _refreshRemoteConstants();
    if (_isSearchActive) {
      if (_algoliaBrowseApiKey.isEmpty) {
        throw StateError('AnimeWitcher catalog request failed.');
      }
      const hitsPerPage = _mainListBrowseHitsPerPage;
      final pageNumber = safeOffset ~/ hitsPerPage;
      final payload = await _algoliaBrowseGet(
        index: 'series',
        appId: _algoliaAppId,
        apiKey: _algoliaBrowseApiKey,
        page: pageNumber,
        hitsPerPage: hitsPerPage,
        filters: _filterGroup('details.season', <String>[value], 'OR'),
        attributes: _comingSoonBrowseAttributes,
        throwOnFailure: true,
      );
      return _mediaPageFromAlgolia(
        payload,
        pageNumber: pageNumber,
        hitsPerPage: hitsPerPage,
      );
    }

    final safeLimit = limit.clamp(1, _firestoreMainQueryLimit).toInt();
    return _firestoreAnimeListPage(
      fieldPath: 'details.season',
      equalTo: value,
      offset: safeOffset,
      limit: safeLimit,
    );
  }

  /// Loads anime that belong to exactly the same AnimeWitcher studio.
  /// Uses the studio facet directly instead of a fuzzy text search.
  Future<ProviderMediaPage> getStudioPage(
    String studio, {
    int offset = 0,
    int limit = 30,
  }) async {
    final value = studio.trim();
    final safeOffset = offset < 0 ? 0 : offset;
    if (value.isEmpty) {
      return ProviderMediaPage(
        items: const <MultimediaItem>[],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }

    await _refreshRemoteConstants();
    if (_algoliaBrowseApiKey.isEmpty) {
      throw StateError('AnimeWitcher studio catalog request failed.');
    }

    final safeLimit = limit.clamp(1, _mainListBrowseHitsPerPage).toInt();
    final pageNumber = safeOffset ~/ safeLimit;
    final payload = await _algoliaBrowseGet(
      index: 'series',
      appId: _algoliaAppId,
      apiKey: _algoliaBrowseApiKey,
      page: pageNumber,
      hitsPerPage: safeLimit,
      filters: _filterGroup('details.studio', <String>[value], 'OR'),
      attributes: _searchAttributes,
      throwOnFailure: true,
    );
    return _mediaPageFromAlgolia(
      payload,
      pageNumber: pageNumber,
      hitsPerPage: safeLimit,
    );
  }

  Future<ProviderMediaPage> _mediaPageFromAlgolia(
    Map<String, dynamic> payload, {
    required int pageNumber,
    required int hitsPerPage,
    bool recent = false,
    bool includeBroadcastAiring = false,
  }) async {
    final rawHits = _list(payload['hits']);
    final items = await _dedupeHits(
      rawHits,
      recent: recent,
      includeBroadcastAiring: includeBroadcastAiring,
    );
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final hasMore = nbPages > 0
        ? pageNumber + 1 < nbPages
        : rawHits.length >= hitsPerPage;
    return ProviderMediaPage(
      items: items,
      nextOffset: (pageNumber + 1) * hitsPerPage,
      hasMore: hasMore,
    );
  }

  Future<ProviderMediaPage> _firestoreAnimeListPage({
    required String fieldPath,
    required String equalTo,
    required int offset,
    required int limit,
    CancelToken? cancelToken,
    bool includeBroadcastAiring = false,
  }) async {
    final query = <String, dynamic>{
      'from': const <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': 'anime_list'},
      ],
      'where': <String, dynamic>{
        'fieldFilter': <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': fieldPath},
          'op': 'EQUAL',
          'value': <String, dynamic>{'stringValue': equalTo},
        },
      },
      'orderBy': const <Map<String, dynamic>>[
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': '__name__'},
          'direction': 'ASCENDING',
        },
      ],
      if (offset > 0) 'offset': offset,
      'limit': limit + 1,
    };
    final raw = await _firestoreRestRunQueryIfOk(
      query,
      cancelToken: cancelToken,
    );
    // If disposal or refresh won the race after the body reached Dio,
    // don't project a retired page into catalogue items.
    if (cancelToken?.cancelError case final cancellation?) {
      throw cancellation;
    }
    if (raw == null) {
      throw StateError('AnimeWitcher catalog request failed.');
    }
    final hits = <Map<String, dynamic>>[];
    for (final rowRaw in raw) {
      final hit = _firestoreDocumentHit(_readHitMap(rowRaw)['document']);
      if (hit.isNotEmpty) hits.add(hit);
    }
    final items = await _dedupeHits(
      hits,
      includeBroadcastAiring: includeBroadcastAiring,
    );
    final hasMore = hits.length > limit;
    final visible = items.take(limit).toList(growable: false);
    final consumed = hasMore ? limit : hits.length;
    return ProviderMediaPage(
      items: visible,
      nextOffset: offset + consumed,
      hasMore: hasMore,
    );
  }

  /// Loads the complete weekly map for existing callers. The page-based UI
  /// normally avoids this path, but this bounded cache preserves the original
  /// Algolia fallback without repeating it for every tab or pagination step.
  Future<Map<String, List<MultimediaItem>>> getBroadcastSchedule({
    bool refresh = false,
  }) async {
    final now = DateTime.now();
    final cached = _broadcastScheduleCache;
    if (!refresh &&
        cached != null &&
        _broadcastScheduleExpiresAt.isAfter(now)) {
      return _filterBroadcastSchedule(cached);
    }
    final inFlight = _broadcastScheduleRequest;
    if (!refresh && inFlight != null) return inFlight;

    final request = _loadBroadcastSchedule();
    _broadcastScheduleRequest = request;
    try {
      final schedule = await request;
      _broadcastScheduleCache = schedule;
      _broadcastScheduleExpiresAt = DateTime.now().add(_broadcastScheduleTtl);
      return _filterBroadcastSchedule(schedule);
    } finally {
      if (identical(_broadcastScheduleRequest, request)) {
        _broadcastScheduleRequest = null;
      }
    }
  }

  Future<Map<String, List<MultimediaItem>>> _loadBroadcastSchedule() async {
    final grouped = <String, List<Map<String, dynamic>>>{
      for (final day in animeWitcherBroadcastDays)
        day: <Map<String, dynamic>>[],
    };

    var foundScheduleHits = false;

    if (!foundScheduleHits) {
      final values = animeWitcherBroadcastDays
          .map<Map<String, dynamic>>(
            (day) => <String, dynamic>{'stringValue': day},
          )
          .toList(growable: false);
      final raw = await _firestoreRestRunQuery(<String, dynamic>{
        'from': const <Map<String, dynamic>>[
          <String, dynamic>{'collectionId': 'anime_list'},
        ],
        'where': <String, dynamic>{
          'fieldFilter': <String, dynamic>{
            'field': const <String, dynamic>{'fieldPath': 'show_time'},
            'op': 'IN',
            'value': <String, dynamic>{
              'arrayValue': <String, dynamic>{'values': values},
            },
          },
        },
        'limit': 500,
      });
      for (final rowRaw in raw) {
        final hit = _firestoreDocumentHit(_readHitMap(rowRaw)['document']);
        if (hit.isEmpty) continue;
        final day = _text(hit['show_time']);
        final bucket = grouped[day];
        if (bucket == null) continue;
        bucket.add(hit);
        foundScheduleHits = true;
      }
    }

    if (!foundScheduleHits) {
      final algolia = await _algoliaQuery(
        'series',
        query: '',
        page: 0,
        hitsPerPage: 100,
        filters: _filterGroup('details.state', const <String>['مستمر'], 'OR'),
        attributes: _broadcastAttributes,
      );
      for (final rawHit in _list(algolia['hits'])) {
        final hit = _map(rawHit);
        if (hit.isEmpty) continue;
        final details = _map(hit['details']);
        final day = _text(
          hit['show_time'] ??
              hit['showTime'] ??
              details['show_time'] ??
              details['showTime'],
        );
        grouped[day]?.add(hit);
      }
    }

    final lists = await Future.wait(
      animeWitcherBroadcastDays.map(
        (day) => _dedupeHits(
          grouped[day]!,
          applyEcchiFilter: false,
          includeBroadcastAiring: true,
        ),
      ),
    );
    return <String, List<MultimediaItem>>{
      for (var i = 0; i < animeWitcherBroadcastDays.length; i++)
        animeWitcherBroadcastDays[i]: lists[i],
    };
  }

  Map<String, List<MultimediaItem>> _filterBroadcastSchedule(
    Map<String, List<MultimediaItem>> schedule,
  ) {
    return <String, List<MultimediaItem>>{
      for (final entry in schedule.entries)
        entry.key: _filterEcchiItems(entry.value),
    };
  }

  /// APK ShowsTime: Algolia `series` searchAsync with `show_time`, then
  /// Firestore `anime_list` on request failure. No `is_search_active` gate.
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    final normalizedDay = day.trim();
    if (!animeWitcherBroadcastDays.contains(normalizedDay)) {
      return const ProviderMediaPage(
        items: <MultimediaItem>[],
        nextOffset: 0,
        hasMore: false,
      );
    }
    final safeOffset = offset < 0 ? 0 : offset;
    const safeLimit = _scheduleHitsPerPage;
    final filters = _filterGroup('show_time', <String>[normalizedDay], 'OR');
    try {
      await _refreshRemoteConstants();
      if (_algoliaApiKey.isEmpty) {
        throw StateError('AnimeWitcher catalog request failed.');
      }
      final pageNumber = safeOffset ~/ safeLimit;
      final payload = await _algoliaQuery(
        'series',
        query: '',
        page: pageNumber,
        hitsPerPage: safeLimit,
        maxHitsPerPage: safeLimit,
        filters: filters,
        attributes: _broadcastAttributes,
        cancelToken: cancelToken,
        throwOnFailure: true,
      );
      return _mediaPageFromAlgolia(
        payload,
        pageNumber: pageNumber,
        hitsPerPage: safeLimit,
        includeBroadcastAiring: true,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled == true) rethrow;
    }

    return _firestoreAnimeListPage(
      fieldPath: 'show_time',
      equalTo: normalizedDay,
      offset: safeOffset,
      limit: safeLimit,
      cancelToken: cancelToken,
      includeBroadcastAiring: true,
    );
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    final page = await searchPage(
      query,
      const ProviderSearchFilters(),
      offset: 0,
      limit: searchPageSize,
      cancelToken: cancelToken,
    );
    return page.items;
  }

  @override
  Future<List<MultimediaItem>> searchWithFilters(
    String query,
    ProviderSearchFilters filters, {
    CancelToken? cancelToken,
  }) async {
    final page = await searchPage(
      query,
      filters,
      offset: 0,
      limit: searchPageSize,
      cancelToken: cancelToken,
    );
    return page.items;
  }

  String _searchIndexForSort(String sort) {
    switch (sort.trim().toLowerCase()) {
      case 'favorites':
        // AnimeWitcher's source app labels the primary series index as
        // "Most favorited".
        return 'series';
      case 'year_asc':
        return 'series_year_asc';
      case 'year_desc':
        return 'series_year_desc';
      case 'name_asc':
        return 'series_name_asc';
      case 'name_desc':
        return 'series_name_desc';
      case 'rating':
        return 'series_ranking_mal';
      case 'date_added':
        return 'series_date_created';
      default:
        return 'series';
    }
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => _searchAnimePage(
    query,
    filters,
    offset: offset,
    limit: limit,
    cancelToken: cancelToken,
  );

  /// Same page zero as [searchPage]. Also observes the policy under which it
  /// was read, so the consuming Search All screen can hand it off safely.
  Future<({ProviderMediaPage page, NativeAnimeSearchScope? scope})>
  readCommittedAnimePreview(
    String query,
    ProviderSearchFilters filters, {
    CancelToken? cancelToken,
  }) async {
    NativeAnimeSearchScope? scope;
    final page = await _searchAnimePage(
      query,
      filters,
      offset: 0,
      limit: searchPageSize,
      cancelToken: cancelToken,
      recordScope: (value) => scope = value,
    );
    return (page: page, scope: scope);
  }

  Future<ProviderMediaPage> _searchAnimePage(
    String query,
    ProviderSearchFilters filters, {
    required int offset,
    required int limit,
    CancelToken? cancelToken,
    void Function(NativeAnimeSearchScope)? recordScope,
  }) async {
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      throw const AnimeWitcherSearchDisabledException('لا يوجد بيانات');
    }
    final text = query.trim();
    final expression = _buildFilters(filters);
    final safeLimit = limit.clamp(10, 50).toInt();
    final safeOffset = offset < 0 ? 0 : offset;
    final pageNumber = safeOffset ~/ safeLimit;
    // Ordinary search uses its selected sort index. The separate
    // "قائمة الأنمي" catalog explicitly requests `series_name_asc` with an
    // empty query, without altering the Search tab's usual `series` default.
    final searchIndex = _searchIndexForSort(filters.sort);
    final scope = recordScope == null ? null : _committedAnimeSearchScope;
    final payload = await _algoliaQuery(
      searchIndex,
      query: text,
      page: pageNumber,
      hitsPerPage: safeLimit,
      filters: expression,
      attributes: _searchAttributes,
      highlight: false, // Cards render raw catalog fields, not match markup.
      cancelToken: cancelToken,
      throwOnFailure: true,
    );
    final rawHits = _list(payload['hits']);
    final matchesBeforeMapping =
        scope != null && canTransferCommittedAnimePage(scope);
    final items = await _dedupeHits(rawHits);
    if (scope != null &&
        matchesBeforeMapping &&
        canTransferCommittedAnimePage(scope)) {
      recordScope!(scope);
    }
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final hasMore = nbPages > 0
        ? pageNumber + 1 < nbPages
        : rawHits.length >= safeLimit;
    return ProviderMediaPage(
      items: items,
      nextOffset: (pageNumber + 1) * safeLimit,
      hasMore: hasMore,
    );
  }

  @override
  Future<ProviderMediaPage> searchAnimationPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      throw const AnimeWitcherSearchDisabledException('لا يوجد بيانات');
    }

    final safeLimit = limit.clamp(10, 50).toInt();
    final safeOffset = offset < 0 ? 0 : offset;
    final pageNumber = safeOffset ~/ safeLimit;
    // `all_animation` has nothing to filter on, but every title in it is
    // also in the anime catalog tagged انميشن, which filters like any anime.
    // Filtered, the search goes there with that tag added.
    final filtered = filters.isNotEmpty || _isCustomSort(filters.sort);
    final payload = await _algoliaQuery(
      filtered ? _searchIndexForSort(filters.sort) : 'all_animation',
      query: query.trim(),
      page: pageNumber,
      hitsPerPage: safeLimit,
      filters: filtered
          ? <String>[
              _buildFilters(filters),
              _filterGroup('tags', const <String>[_animationTag], 'AND'),
            ].where((value) => value.isNotEmpty).join(' AND ')
          : '',
      attributes: _searchAttributes,
      cancelToken: cancelToken,
      throwOnFailure: true,
    );
    final rawHits = _list(payload['hits']);
    final items = await _dedupeHits(rawHits);
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final hasMore = nbPages > 0
        ? pageNumber + 1 < nbPages
        : rawHits.length >= safeLimit;
    return ProviderMediaPage(
      items: items,
      nextOffset: (pageNumber + 1) * safeLimit,
      hasMore: hasMore,
    );
  }

  /// Whether a sort asks for something other than the catalog's default,
  /// most favorited, which is the order every index already comes in.
  static bool _isCustomSort(String sort) {
    final value = sort.trim().toLowerCase();
    return value.isNotEmpty && value != 'favorites';
  }

  /// The genre the anime catalog marks animation with.
  static const String _animationTag = 'انميشن';

  String _mangaSearchIndexForSort(String sort) {
    // The live September 2026 backend currently exposes only this Manga sort
    // index. Keep unsupported sort values on the verified index instead of
    // issuing guaranteed-failing requests to stale APK-era replicas.
    return 'manga_views_desc';
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      throw const AnimeWitcherSearchDisabledException('لا يوجد بيانات');
    }

    final safeLimit = limit.clamp(10, 50).toInt();
    final safeOffset = offset < 0 ? 0 : offset;
    // The index keeps one order, most read. Any filter, or any other order,
    // is worked out here over the whole catalog.
    if (filters.isNotEmpty || _isCustomSort(filters.sort)) {
      return _filteredMangaPage(
        query.trim(),
        filters,
        consumed: safeOffset,
        limit: safeLimit,
        cancelToken: cancelToken,
      );
    }
    final pageNumber = safeOffset ~/ safeLimit;
    final text = query.trim();
    final payload = await _algoliaQuery(
      _mangaSearchIndexForSort(filters.sort),
      query: text,
      page: pageNumber,
      hitsPerPage: safeLimit,
      attributes: _mangaCardAttributes,
      // Text-search cards use raw fields, not the extra matched-text copies.
      // Preserve the existing empty-query and other catalogue request plans.
      highlight: text.isEmpty,
      cancelToken: cancelToken,
      throwOnFailure: true,
    );
    final rawHits = _list(payload['hits']);
    final items = _dedupeMangaSearchHits(rawHits);
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final hasMore = nbPages > 0
        ? pageNumber + 1 < nbPages
        : rawHits.length >= safeLimit;
    return ProviderMediaPage(
      items: items,
      nextOffset: (pageNumber + 1) * safeLimit,
      hasMore: hasMore,
    );
  }

  List<MultimediaItem> _dedupeMangaSearchHits(Iterable<dynamic> rawHits) {
    final items = <MultimediaItem>[];
    final seen = <String>{};
    for (final raw in rawHits) {
      final source = _map(raw);
      if (source.isEmpty) continue;
      final item = mapAnimeWitcherMangaHit(source);
      if (item.title.isEmpty || item.url.endsWith('/manga/')) continue;
      if (seen.add(item.url)) items.add(item);
    }

    return items;
  }

  /// The manga filters the catalog's own fields support: genre, type,
  /// status and year. What each holds was read off the live catalog.
  @override
  Future<ProviderSearchFilterOptions> getMangaSearchFilterOptions() async {
    final now = DateTime.now().year;
    return ProviderSearchFilterOptions(
      statuses: const <String>['مستمر', 'مكتمل', 'تم ايقاف انتاجه'],
      types: const <String>['مانهوا', 'مانجا', 'ون شوت', 'رواية'],
      years: <String>[for (var year = now + 1; year >= 1980; year--) '$year'],
      genres: const <String>[
        'خيال',
        'رومانسي',
        'اكشن',
        'دراما',
        'مغامرات',
        'كوميدي',
        'عالم مختلف',
        'شونين',
        'مدرسي',
        'فنون قتالية',
        'اعادة بعث',
        'شوجو',
        'سفر عبر الزمن',
        'خارق للطبيعة',
        'غموض',
        'قوة خارقة',
        'تاريخي',
        'شريحة من الحياة',
        'حريم',
        'دموي',
        'سينين',
        'رعب',
        'رياضي',
        'اثارة',
        'تشويق',
        'نفسي',
        'جوسي',
        'خيال علمي',
        'لعبة',
        'اساطير',
        'نجاة',
        'عسكري',
        'سحر',
        'طعام',
        'مصاصي دماء',
        'مكان عمل',
        'جريمة منظمة',
        'العاب خطيرة',
        'موسيقي',
        'تحقيق',
        'رياضات قتالية',
      ],
    );
  }

  @visibleForTesting
  static int get debugMangaGenreNormalizations =>
      _MangaCatalogFilter._debugGenreNormalizations;

  /// Whether one raw manga record passes [filters]: any chosen status, type
  /// and year, and every chosen genre, as the anime filters combine them.
  @visibleForTesting
  static bool mangaHitMatchesFilters(
    Map<String, Object?> hit,
    ProviderSearchFilters filters,
  ) => _MangaCatalogFilter(filters).matches(hit);

  /// Whole-catalog reads of the manga index, per search text, for the
  /// searches it cannot answer itself: a filter, or an order other than its
  /// own. Kept a few minutes, so paging through the results reads nothing.
  final _mangaCatalogCache = <String, _MangaCatalog>{};
  final _mangaCatalogRequests =
      <(String query, String index), Future<_MangaCatalog>>{};
  int _mangaCatalogGeneration = 0;

  static const Duration _mangaCatalogTtl = Duration(minutes: 10);
  static const int _maxSharedMangaCatalogRequests = 4;
  static final _plainMangaCatalogMapType = <String, dynamic>{}.runtimeType;

  /// Do not keep an account's catalog or share its pending requests after a
  /// change of account or search configuration.
  void invalidateMangaCatalog() {
    _mangaCatalogCache.clear();
    _invalidateMangaCatalogRequests();
  }

  void _invalidateMangaCatalogRequests() {
    _mangaCatalogGeneration++;
    _mangaCatalogRequests.clear();
  }

  // Unfiltered search and the configured Home manga rail both return actual
  // card summaries. Keep their story and every legacy top-level alias,
  // including whole localized/nested containers. The separate full-catalog
  // filter path deliberately retains its existing leaner projection.
  static const _mangaCardAttributes = <String>[
    'objectID', 'manga_id', 'mangaId', 'id', 'path',
    'name', 'manga_name', 'title', 'type', 'manga_type',
    'english_title', 'englishTitle', 'name_english', 'manga_name_english',
    'mangalek_page_url', 'mangalekPageUrl',
    'mal_id', 'malId', 'aniList_id', 'anilist_id', 'anilistId',
    'details', 'rating', 'poster',
    'image', 'poster_uri', 'posterUrl', 'poster_url', 'cover_uri', 'coverUrl',
    'detailsState', 'statictes', 'status', 'state', 'year', 'tags',
    'story', 'story_ar',
  ];

  /// Only what a card, a filter and a sort read. The whole record, story and
  /// all, is about seven times the size, and opening a manga fetches its full
  /// details separately anyway.
  @visibleForTesting
  static const List<String> mangaCatalogAttributes = <String>[
    'objectID',
    'manga_id',
    'path',
    'name',
    'manga_name',
    'title',
    'english_title',
    'poster',
    'poster_uri',
    'poster_url',
    'cover_uri',
    'type',
    'tags',
    'details',
    'rating',
    'mal_id',
    'aniList_id',
    'mangalek_page_url',
  ];

  Future<_MangaCatalog> _mangaCatalog(
    String query,
    String sort, {
    CancelToken? cancelToken,
  }) async {
    final key = query.trim().toLowerCase();
    final cached = _mangaCatalogCache[key];
    if (cached != null) {
      if (DateTime.now().difference(cached.at) < _mangaCatalogTtl) {
        return cached;
      }
      cached._prepared = null;
    }

    final index = _mangaSearchIndexForSort(sort);
    final generation = _mangaCatalogGeneration;
    if (cancelToken != null) {
      return _fetchMangaCatalog(query, index, key, generation, cancelToken);
    }
    // Pending calls must use exactly the same transport plan, including the
    // query's case. Sort/filter affect the view, not this index request.
    final requestKey = (query, index);
    final inFlight = _mangaCatalogRequests[requestKey];
    if (inFlight != null) return inFlight;
    final request = _fetchMangaCatalog(query, index, key, generation, null);
    if (_mangaCatalogRequests.length >= _maxSharedMangaCatalogRequests) {
      return request;
    }
    _mangaCatalogRequests[requestKey] = request;
    try {
      return await request;
    } finally {
      if (identical(_mangaCatalogRequests[requestKey], request)) {
        final _ = _mangaCatalogRequests.remove(requestKey);
      }
    }
  }

  Future<_MangaCatalog> _fetchMangaCatalog(
    String query,
    String index,
    String key,
    int generation,
    CancelToken? cancelToken,
  ) async {
    const batch = 1000;
    const maxPages = 5;
    final hits = <Map<String, Object?>>[];
    for (var page = 0; page < maxPages; page++) {
      final payload = await _algoliaQuery(
        index,
        query: query,
        page: page,
        hitsPerPage: batch,
        maxHitsPerPage: batch,
        attributes: mangaCatalogAttributes,
        highlight: false,
        cancelToken: cancelToken,
        throwOnFailure: true,
      );
      final raw = _list(payload['hits']);
      for (final hit in raw) {
        // Decoded JSON rows already have ordinary string keys. Copy once
        // for cache ownership; legacy and custom maps still normalize first.
        if (hit is Map<String, dynamic> &&
            hit.runtimeType == _plainMangaCatalogMapType) {
          if (hit.isNotEmpty) hits.add(Map<String, Object?>.from(hit));
          continue;
        }
        final source = _map(hit);
        if (source.isNotEmpty) hits.add(Map<String, Object?>.from(source));
      }
      final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
      if (raw.length < batch || (nbPages > 0 && page + 1 >= nbPages)) break;
    }
    final catalog = _MangaCatalog(DateTime.now(), hits);
    if (generation == _mangaCatalogGeneration) {
      if (_mangaCatalogCache.length >= 4) {
        _mangaCatalogCache.remove(_mangaCatalogCache.keys.first);
      }
      _mangaCatalogCache[key] = catalog;
    }
    return catalog;
  }

  /// Orders raw manga records by one of the search sorts. The index's own
  /// order (most read) stands for "favorites"; names compare as written;
  /// years put a record without one last either way.
  @visibleForTesting
  static List<Map<String, Object?>> sortMangaHits(
    List<Map<String, Object?>> hits,
    String sort,
  ) => _sortMangaHits(hits, sort, reuseUnsortedInput: false);

  static List<Map<String, Object?>> _sortMangaHits(
    List<Map<String, Object?>> hits,
    String sort, {
    required bool reuseUnsortedInput,
  }) {
    int? yearOf(Map<String, Object?> hit) {
      final details = hit['details'];
      final raw = details is Map ? details['year'] : null;
      final year = int.tryParse('${raw ?? ''}');
      return year == null || year <= 0 ? null : year;
    }

    String nameOf(Map<String, Object?> hit) =>
        '${hit['name'] ?? hit['manga_name'] ?? hit['title'] ?? ''}'
            .trim()
            .toLowerCase();

    List<Map<String, Object?>> sortedBy<Key>(
      Key Function(Map<String, Object?>) selectKey,
      int Function(Key, Key) compare,
    ) {
      // Keep the same comparisons and tie order without hashing raw rows.
      final order = List<int>.generate(
        hits.length,
        (index) => index,
        growable: false,
      );
      final keys = List<Key>.generate(
        hits.length,
        (index) => selectKey(hits[index]),
        growable: false,
      );
      order.sort((a, b) => compare(keys[a], keys[b]));
      return List<Map<String, Object?>>.generate(
        hits.length,
        (index) => hits[order[index]],
      );
    }

    if (hits.length < 2) return List<Map<String, Object?>>.of(hits);
    switch (sort) {
      case 'name_asc' || 'name_desc':
        final ascending = sort == 'name_asc';
        return sortedBy(
          nameOf,
          (a, b) => ascending ? a.compareTo(b) : b.compareTo(a),
        );
      case 'year_asc' || 'year_desc':
        final ascending = sort == 'year_asc';
        return sortedBy(yearOf, (ya, yb) {
          if (ya == null && yb == null) return 0;
          if (ya == null) return 1;
          if (yb == null) return -1;
          return ascending ? ya.compareTo(yb) : yb.compareTo(ya);
        });
      default:
        // Only the private catalogue projector owns its filtered list.
        // Its prepared view is read by index, never exposed or mutated.
        return reuseUnsortedInput ? hits : List<Map<String, Object?>>.of(hits);
    }
  }

  /// A manga search the index cannot run itself, run here over the whole
  /// catalog: filtered, put in order, then served a page at a time.
  Future<ProviderMediaPage> _filteredMangaPage(
    String query,
    ProviderSearchFilters filters, {
    required int consumed,
    required int limit,
    CancelToken? cancelToken,
  }) async {
    final catalog = await _mangaCatalog(
      query,
      filters.sort,
      cancelToken: cancelToken,
    );
    final matching = catalog.matching(filters);
    final items = <MultimediaItem>[];
    final seen = <String>{};
    var position = consumed;
    while (position < matching.length && items.length < limit) {
      final item = mapAnimeWitcherMangaHit(matching[position]);
      position++;
      if (item.title.isEmpty || item.url.endsWith('/manga/')) continue;
      if (seen.add(item.url)) items.add(item);
    }
    return ProviderMediaPage(
      items: items,
      nextOffset: position,
      hasMore: position < matching.length,
    );
  }

  String _mangaIdFromUrl(String url) {
    final uri = safeTryParseUri(url.trim());
    if (uri == null || uri.pathSegments.isEmpty) return '';
    final segments = uri.pathSegments
        .where((value) => value.isNotEmpty)
        .toList();
    if (segments.length < 2 || segments[segments.length - 2] != 'manga') {
      return '';
    }
    return segments.last.trim();
  }

  @override
  Future<MultimediaItem> getMangaDetails(String url) async {
    final id = _mangaIdFromUrl(url);
    if (id.isEmpty) {
      throw StateError('AnimeWitcher Manga id is missing.');
    }

    final cached = _mangaDetailsCache[id];
    if (cached != null &&
        _mangaDetailsExpiresAt[id]?.isAfter(DateTime.now()) == true) {
      return cached;
    }

    // Quick previews, the details route and chapter source fallback can all
    // need the same canonical document before its cache has warmed.
    final inFlight = _mangaDetailsRequests[id];
    if (inFlight != null) return inFlight;
    final request = () async {
      final fields = await _firestoreDocumentFields('manga_list/$id');
      if (fields.isEmpty) {
        throw StateError('AnimeWitcher Manga was not found.');
      }
      final item = mapAnimeWitcherMangaHit(<String, Object?>{
        'objectID': id,
        ...fields,
      }, includeReferenceDetails: true);
      _mangaDetailsCache[id] = item;
      _mangaDetailsExpiresAt[id] = DateTime.now().add(_detailDataTtl);
      return item;
    }();
    _mangaDetailsRequests[id] = request;
    try {
      return await request;
    } finally {
      if (identical(_mangaDetailsRequests[id], request)) {
        _mangaDetailsRequests.remove(id);
      }
    }
  }

  Future<String> _mangaHtml(
    String url, {
    String? referer,
    CancelToken? cancelToken,
    bool Function(String html)? acceptHtml,
  }) async {
    final original = safeTryParseUri(url.trim());
    if (original == null ||
        (original.scheme != 'https' && original.scheme != 'http') ||
        original.host.isEmpty) {
      throw StateError('AnimeWitcher Manga source URL is invalid.');
    }

    Object? lastError;
    final hosts = <String>[
      original.host,
      for (final host in _mangaLekMirrorHosts)
        if (host != original.host) host,
    ];
    for (final host in hosts) {
      final uri = original.replace(scheme: 'https', host: host);
      final parsedReferer = referer == null || referer.isEmpty
          ? null
          : safeTryParseUri(referer);
      final effectiveReferer = parsedReferer == null
          ? 'https://$host/'
          : parsedReferer.replace(scheme: 'https', host: host).toString();
      try {
        final response = await _dio.get<dynamic>(
          uri.toString(),
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: <String, String>{
              'User-Agent':
                  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
                  'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 '
                  'Mobile/15E148 Safari/604.1',
              'Accept': 'text/html,application/xhtml+xml',
              'Referer': effectiveReferer,
            },
            connectTimeout: _httpTimeout,
            receiveTimeout: _httpTimeout,
            sendTimeout: _httpTimeout,
            validateStatus: (status) =>
                status != null && status >= 200 && status < 500,
          ),
        );
        final status = response.statusCode ?? 0;
        final html = response.data?.toString() ?? '';
        if (status >= 200 && status < 300 && html.isNotEmpty) {
          if (acceptHtml == null || acceptHtml(html)) return html;
          lastError = StateError(
            'AnimeWitcher Manga source returned unexpected content.',
          );
          continue;
        }
        lastError = StateError(
          'AnimeWitcher Manga source request failed with status $status.',
        );
      } catch (error) {
        lastError = error;
      }
    }
    throw StateError(
      'AnimeWitcher Manga source failed on all mirrors: '
      '${lastError.runtimeType}.',
    );
  }

  String _mangaArchiveSlug(String sourceUrl) {
    final uri = safeTryParseUri(sourceUrl.trim());
    if (uri == null) return '';
    final segments = uri.pathSegments
        .where((segment) => segment.trim().isNotEmpty)
        .toList();
    for (var index = segments.length - 1; index >= 0; index--) {
      final segment = segments[index].trim();
      if (segment.isEmpty ||
          segment == 'manga' ||
          segment == 'tag' ||
          segment == 'category' ||
          segment == 'page' ||
          RegExp(r'^[0-9]+$').hasMatch(segment)) {
        continue;
      }
      return segment;
    }
    return '';
  }

  int _debugMangaArchiveChapterParses = 0;

  @visibleForTesting
  int get debugMangaArchiveChapterParses => _debugMangaArchiveChapterParses;

  List<MangaChapter> _parseMangaArchivePage({
    required String html,
    required String mangaId,
    required String documentUrl,
  }) {
    assert(() {
      _debugMangaArchiveChapterParses++;
      return true;
    }());
    return parseMangaLekArchiveChapters(
      html: html,
      mangaId: mangaId,
      documentUrl: documentUrl,
      sortDescending: false,
    );
  }

  Future<List<MangaChapter>> _loadMangaArchiveChapters({
    required String sourceUrl,
    required String mangaId,
    int maxPages = 50,
  }) async {
    final slug = _mangaArchiveSlug(sourceUrl);
    if (slug.isEmpty) return const <MangaChapter>[];

    final encodedSlug = Uri.encodeComponent(slug);
    final roots = <String>[
      'https://manga-leko.net/tag/' + encodedSlug + '/',
      'https://manga-leko.net/category/' + encodedSlug + '/',
    ];

    for (final root in roots) {
      final chaptersByKey = <String, MangaChapter>{};
      var currentUrl = root;
      final visited = <String>{};

      for (var page = 0; page < maxPages; page++) {
        if (!visited.add(currentUrl)) break;
        try {
          // Reuse the accepted page's unique chapters in encounter order,
          // not a rejected mirror or previous page. The global first-wins
          // merge uses the same number keys, then sorts the unique result
          // once. The original document URL remains unchanged.
          List<MangaChapter>? accepted;
          final html = await _mangaHtml(
            currentUrl,
            acceptHtml: (html) {
              final chapters = _parseMangaArchivePage(
                html: html,
                mangaId: mangaId,
                documentUrl: currentUrl,
              );
              if (chapters.isEmpty) return false;
              accepted = chapters;
              return true;
            },
          );
          final parsed = accepted!;
          for (final chapter in parsed) {
            final key = chapter.number?.toString() ?? chapter.url;
            chaptersByKey.putIfAbsent(key, () => chapter);
          }

          if (page + 1 >= maxPages) break;
          final next = parseMangaLekArchiveNextPage(
            html: html,
            documentUrl: currentUrl,
          );
          if (next == null || next.isEmpty) break;
          currentUrl = next;
        } catch (_) {
          break;
        }
      }

      if (chaptersByKey.isNotEmpty) {
        final chapters = chaptersByKey.values.toList()
          ..sort((a, b) => (b.number ?? -1).compareTo(a.number ?? -1));
        return List<MangaChapter>.unmodifiable(chapters);
      }
    }
    return const <MangaChapter>[];
  }

  double? _firestoreMangaChapterNumber(String name, String docId) {
    final label = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(name)?.group(0);
    final normalized = label?.replaceAll(',', '.');
    return double.tryParse(normalized ?? '') ?? double.tryParse(docId);
  }

  String _mangaChapterRoutePrefix(String mangaId) =>
      'https://animewitcher.com/manga/${Uri.encodeComponent(mangaId)}/chapters/';

  bool _mangaChapterStringOrNull(dynamic value) =>
      value == null || value is String;

  Map<String, dynamic> _readMangaChapterSummaryFields(Map raw) {
    // This synchronous projection retains only scalar DTO fields. A plain
    // string-key row with scalar consumed values needs no second snapshot.
    // Preserve the original strict Map.from key checks, custom traversal,
    // and shallow snapshot before any value stringification.
    if (raw is Map<String, dynamic> &&
        raw.runtimeType == _plainEpisodeMapType &&
        _mangaChapterStringOrNull(raw['doc_id']) &&
        _mangaChapterStringOrNull(raw['name']) &&
        _mangaChapterStringOrNull(
          raw['date'] ?? raw['published_at'] ?? raw['publishedAt'],
        )) {
      return raw;
    }
    return Map<String, dynamic>.from(raw);
  }

  MangaChapter? _mangaChapterFromFields(
    Map<String, dynamic> fields, {
    required String mangaId,
    required String Function() chapterUrlPrefix,
    String documentId = '',
  }) {
    final docId = _text(fields['doc_id']);
    final chapterId = documentId.isNotEmpty ? documentId : docId;
    final name = fields['name']?.toString() ?? '';
    if (chapterId.isEmpty || name.trim().isEmpty) return null;
    final publishedRaw =
        fields['date'] ?? fields['published_at'] ?? fields['publishedAt'];
    final publishedText = _text(publishedRaw);
    return MangaChapter(
      id: chapterId,
      mangaId: mangaId,
      url: '${chapterUrlPrefix()}${Uri.encodeComponent(chapterId)}',
      name: name,
      number: _firestoreMangaChapterNumber(name, docId),
      publishedAt: publishedText.isEmpty
          ? null
          : DateTime.tryParse(publishedText),
    );
  }

  MangaChapter? _firestoreMangaChapter(
    dynamic raw, {
    required String mangaId,
    required String Function() chapterUrlPrefix,
  }) {
    // Only inspect ordinary decoded wrappers directly. The row is used
    // for one immediate document lookup, without invoking user conversions.
    final row = raw is Map<String, dynamic> &&
            raw.runtimeType == _plainEpisodeMapType
        ? raw
        : _map(raw);
    final rawDocument = row['document'];
    if (rawDocument == null) return null;
    // A non-string/custom name may mutate the original document during
    // stringification. Preserve the old shallow snapshot in that case.
    final document = rawDocument is Map<String, dynamic> &&
            rawDocument.runtimeType == _plainEpisodeMapType &&
            _mangaChapterStringOrNull(rawDocument['name'])
        ? rawDocument
        : _map(rawDocument);
    if (document.isEmpty) return null;
    final documentName = _text(document['name']);
    final documentId =
        documentName.isEmpty ? '' : _literalDocumentId(documentName);
    return _mangaChapterFromFields(
      _firestoreFields(document['fields']),
      mangaId: mangaId,
      chapterUrlPrefix: chapterUrlPrefix,
      documentId: documentId,
    );
  }

  Future<List<MangaChapter>> _loadFirestoreMangaSummaryChapters(
    String mangaId,
  ) async {
    final summary = await _firestoreDocumentFields(
      'manga_list/$mangaId/chapters_summery/summery',
    );
    final chapters = <MangaChapter>[];
    final seen = <String>{};
    // Build only when the first valid chapter reaches its URL expression,
    // and reuse within this response, never in a persistent cache.
    String? prefix;
    String chapterUrlPrefix() => prefix ??= _mangaChapterRoutePrefix(mangaId);
    for (final raw in _list(summary['chapters'])) {
      if (raw is! Map) continue;
      final chapter = _mangaChapterFromFields(
        _readMangaChapterSummaryFields(raw),
        mangaId: mangaId,
        chapterUrlPrefix: chapterUrlPrefix,
      );
      if (chapter == null || !seen.add(chapter.id)) continue;
      chapters.add(chapter);
    }
    return List<MangaChapter>.unmodifiable(chapters);
  }

  Future<List<MangaChapter>> _loadFirestoreMangaChapters(String mangaId) async {
    final rows = await _firestoreRestRunQuery(<String, dynamic>{
      'from': const <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': 'chapters'},
      ],
    }, parent: 'manga_list/$mangaId');
    final chapters = <MangaChapter>[];
    final seen = <String>{};
    String? prefix;
    String chapterUrlPrefix() => prefix ??= _mangaChapterRoutePrefix(mangaId);
    for (final raw in rows) {
      final chapter = _firestoreMangaChapter(
        raw,
        mangaId: mangaId,
        chapterUrlPrefix: chapterUrlPrefix,
      );
      if (chapter == null || !seen.add(chapter.id)) continue;
      chapters.add(chapter);
    }
    chapters.sort((a, b) {
      final byNumber = (b.number ?? double.negativeInfinity).compareTo(
        a.number ?? double.negativeInfinity,
      );
      if (byNumber != 0) return byNumber;
      return b.name.compareTo(a.name);
    });
    return List<MangaChapter>.unmodifiable(chapters);
  }

  ({String imageUrl, int order})? _firestoreMangaPageRow(
    dynamic raw, {
    required int fallbackOrder,
  }) {
    final fields = raw is Map && raw.containsKey('document')
        ? _firestoreFields(_map(_map(raw)['document'])['fields'])
        : raw is Map
        ? Map<String, dynamic>.from(raw)
        : const <String, dynamic>{};
    if (fields.isEmpty) return null;
    final imageUrl = _text(fields['image_url'] ?? fields['imageUrl']);
    if (imageUrl.isEmpty) return null;
    final orderRaw =
        fields['order'] ??
        fields['page_number'] ??
        fields['pageNumber'] ??
        fields['name'];
    final order = orderRaw is num
        ? orderRaw.toInt()
        : int.tryParse(_text(orderRaw)) ?? fallbackOrder;
    return (imageUrl: imageUrl, order: order);
  }

  List<MangaPage> _mapFirestoreMangaPages(Iterable<dynamic> rows) {
    final mapped = <({String imageUrl, int order})>[];
    var fallbackOrder = 1;
    for (final raw in rows) {
      final page = _firestoreMangaPageRow(raw, fallbackOrder: fallbackOrder++);
      if (page != null) mapped.add(page);
    }
    mapped.sort((a, b) => a.order.compareTo(b.order));
    return List<MangaPage>.generate(
      mapped.length,
      (index) => MangaPage(index: index, imageUrl: mapped[index].imageUrl),
      growable: false,
    );
  }

  Future<List<MangaPage>> _loadFirestoreMangaPages(
    String mangaId,
    String chapterId,
  ) async {
    // v1.4.9 first checks:
    // manga_list/{manga}/chapters/{chapter}/summary_pages/summery.pages
    // and falls back to the chapter's pages subcollection.
    final summary = await _firestoreDocumentFields(
      'manga_list/$mangaId/chapters/$chapterId/summary_pages/summery',
    );
    final summaryPages = _list(summary['pages']);
    if (summaryPages.isNotEmpty) {
      final pages = _mapFirestoreMangaPages(summaryPages);
      if (pages.isNotEmpty) return pages;
    }

    final rows = await _firestoreRestRunQuery(<String, dynamic>{
      'from': const <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': 'pages'},
      ],
    }, parent: 'manga_list/$mangaId/chapters/$chapterId');
    final pages = _mapFirestoreMangaPages(rows);
    return pages;
  }

  @override
  Future<List<MangaChapter>> getMangaChapters(String url) async {
    final mangaId = _mangaIdFromUrl(url);
    if (mangaId.isEmpty) return const <MangaChapter>[];

    final cached = _mangaChapterCache[mangaId];
    if (cached != null &&
        _mangaChapterExpiresAt[mangaId]?.isAfter(DateTime.now()) == true) {
      return List<MangaChapter>.unmodifiable(cached);
    }

    // v1.4.9 first reads manga_list/{id}/chapters_summery/summery.
    // The direct chapters collection is its pagination/fallback path.
    final summaryChapters = await _loadFirestoreMangaSummaryChapters(mangaId);
    if (summaryChapters.isNotEmpty) {
      _mangaChapterCache[mangaId] = summaryChapters;
      _mangaChapterExpiresAt[mangaId] = DateTime.now().add(_episodeDataTtl);
      return summaryChapters;
    }

    final firestoreChapters = await _loadFirestoreMangaChapters(mangaId);
    if (firestoreChapters.isNotEmpty) {
      _mangaChapterCache[mangaId] = firestoreChapters;
      _mangaChapterExpiresAt[mangaId] = DateTime.now().add(_episodeDataTtl);
      return firestoreChapters;
    }

    final details = await getMangaDetails(url);
    final sourceUrl = details.syncData?['mangalekPageUrl']?.trim() ?? '';
    if (sourceUrl.isEmpty) return const <MangaChapter>[];

    try {
      final html = await _mangaHtml(
        sourceUrl,
        acceptHtml: (html) =>
            RegExp(r'wp-manga-chapter', caseSensitive: false).hasMatch(html),
      );
      final chapters = parseMangaLekChapters(
        html: html,
        mangaId: mangaId,
        documentUrl: sourceUrl,
      );
      if (chapters.isNotEmpty) {
        _mangaChapterCache[mangaId] = chapters;
        _mangaChapterExpiresAt[mangaId] = DateTime.now().add(_episodeDataTtl);
        return List<MangaChapter>.unmodifiable(chapters);
      }
    } catch (_) {
      // Fall through to the current WordPress archive shape.
    }

    final archiveChapters = await _loadMangaArchiveChapters(
      sourceUrl: sourceUrl,
      mangaId: mangaId,
    );
    _mangaChapterCache[mangaId] = archiveChapters;
    _mangaChapterExpiresAt[mangaId] = DateTime.now().add(_episodeDataTtl);
    return List<MangaChapter>.unmodifiable(archiveChapters);
  }

  MangaChapter? _matchingMangaSourceChapter(
    List<MangaChapter> chapters,
    MangaChapter target,
  ) {
    final targetNumber =
        target.number ?? _firestoreMangaChapterNumber(target.name, target.id);
    if (targetNumber != null) {
      for (final chapter in chapters) {
        final number = chapter.number;
        if (number != null && (number - targetNumber).abs() < 0.000001) {
          return chapter;
        }
      }
    }

    final targetId = target.id.trim().toLowerCase();
    final targetName = target.name.trim().toLowerCase();
    for (final chapter in chapters) {
      if (targetId.isNotEmpty && chapter.id.trim().toLowerCase() == targetId) {
        return chapter;
      }
      if (targetName.isNotEmpty &&
          chapter.name.trim().toLowerCase() == targetName) {
        return chapter;
      }
    }
    return null;
  }

  Future<List<MangaPage>> _loadFreshMangaSourcePages(
    String mangaUrl,
    MangaChapter chapter,
    String mangaId,
  ) async {
    final details = await getMangaDetails(mangaUrl);
    final sourceUrl = details.syncData?['mangalekPageUrl']?.trim() ?? '';
    if (sourceUrl.isEmpty) return const <MangaPage>[];

    MangaChapter? sourceChapter;
    try {
      final html = await _mangaHtml(
        sourceUrl,
        acceptHtml: (html) =>
            RegExp(r'wp-manga-chapter', caseSensitive: false).hasMatch(html),
      );
      final parsed = parseMangaLekChapters(
        html: html,
        mangaId: mangaId,
        documentUrl: sourceUrl,
      );
      sourceChapter = _matchingMangaSourceChapter(parsed, chapter);
    } catch (_) {
      // The current source may have moved to the archive layout.
    }

    if (sourceChapter == null) {
      try {
        final archived = await _loadMangaArchiveChapters(
          sourceUrl: sourceUrl,
          mangaId: mangaId,
        );
        sourceChapter = _matchingMangaSourceChapter(archived, chapter);
      } catch (_) {
        sourceChapter = null;
      }
    }
    if (sourceChapter == null) return const <MangaPage>[];

    try {
      final chapterUrl = sourceChapter.url;
      final html = await _mangaHtml(
        chapterUrl,
        referer: sourceUrl,
        acceptHtml: (html) => RegExp(
          r'page-break|reading-content|entry-content|post-content|td-post-content',
          caseSensitive: false,
        ).hasMatch(html),
      );
      final pages = parseMangaLekPages(html: html, chapterUrl: chapterUrl);
      return pages;
    } catch (_) {
      return const <MangaPage>[];
    }
  }

  @override
  Future<List<MangaPage>> refreshMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    final mangaId = chapter.mangaId.trim().isNotEmpty
        ? chapter.mangaId.trim()
        : _mangaIdFromUrl(mangaUrl);
    final chapterId = chapter.id.trim();
    if (mangaId.isEmpty || chapterId.isEmpty) {
      return const <MangaPage>[];
    }

    final key = '$mangaId|$chapterId';
    _mangaPageCache.remove(key);
    _mangaPageExpiresAt.remove(key);

    // Download generations need a genuinely fresh source. Firestore page URLs
    // can outlive the CDN authorization behind them, which otherwise creates
    // a 403 -> retry -> new-generation loop at 0%. Resolve the current
    // AnimeWitcher MangaLek pointer first, then fall back to Firestore if that
    // source is unavailable.
    final freshPages = await _loadFreshMangaSourcePages(
      mangaUrl,
      chapter,
      mangaId,
    );
    if (freshPages.isNotEmpty) {
      _mangaPageCache[key] = freshPages;
      _mangaPageExpiresAt[key] = DateTime.now().add(_episodeDataTtl);
      return List<MangaPage>.unmodifiable(freshPages);
    }

    return getMangaChapterPages(mangaUrl, chapter);
  }

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    final mangaId = chapter.mangaId.trim().isNotEmpty
        ? chapter.mangaId.trim()
        : _mangaIdFromUrl(mangaUrl);
    final chapterId = chapter.id.trim();
    if (mangaId.isEmpty || chapterId.isEmpty) {
      return const <MangaPage>[];
    }

    final key = '$mangaId|$chapterId';
    final cached = _mangaPageCache[key];
    if (cached != null &&
        _mangaPageExpiresAt[key]?.isAfter(DateTime.now()) == true) {
      return List<MangaPage>.unmodifiable(cached);
    }

    final firestorePages = await _loadFirestoreMangaPages(mangaId, chapterId);
    if (firestorePages.isNotEmpty) {
      _mangaPageCache[key] = firestorePages;
      _mangaPageExpiresAt[key] = DateTime.now().add(_episodeDataTtl);
      return firestorePages;
    }

    final freshPages = await _loadFreshMangaSourcePages(
      mangaUrl,
      chapter,
      mangaId,
    );
    if (freshPages.isNotEmpty) {
      _mangaPageCache[key] = freshPages;
      _mangaPageExpiresAt[key] = DateTime.now().add(_episodeDataTtl);
      return List<MangaPage>.unmodifiable(freshPages);
    }

    final chapterUrl = chapter.url.trim();
    final parsedChapterUri = safeTryParseUri(chapterUrl);
    if (parsedChapterUri == null ||
        (parsedChapterUri.scheme != 'https' &&
            parsedChapterUri.scheme != 'http') ||
        parsedChapterUri.host.isEmpty ||
        parsedChapterUri.host == 'animewitcher.com') {
      return const <MangaPage>[];
    }

    final details = await getMangaDetails(mangaUrl);
    final referer = details.syncData?['mangalekPageUrl'];
    final html = await _mangaHtml(
      chapterUrl,
      referer: referer,
      acceptHtml: (html) => RegExp(
        r'page-break|reading-content|entry-content|post-content|td-post-content',
        caseSensitive: false,
      ).hasMatch(html),
    );
    final pages = parseMangaLekPages(html: html, chapterUrl: chapterUrl);
    _mangaPageCache[key] = pages;
    _mangaPageExpiresAt[key] = DateTime.now().add(_episodeDataTtl);
    return List<MangaPage>.unmodifiable(pages);
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, 30).toInt();
    final needed = safeOffset + safeLimit;
    final now = DateTime.now();

    var cached = _latestMangaCache;
    if (cached == null ||
        !_latestMangaExpiresAt.isAfter(now) ||
        cached.length < needed) {
      final section = await _latestMangaHomeSection();
      // Keep requests for the compact shelf bounded by its remote preview
      // limit. Opening View All uses that same index, but a separate load.
      final fetchLimit = (needed + 1)
          .clamp(1, section.hitsPerPage.clamp(1, 100))
          .toInt();
      cached = await _loadLatestManga(section.indexName, hitsPerPage: fetchLimit);
      _latestMangaCache = cached;
      _latestMangaExpiresAt = now.add(_episodeDataTtl);
    }

    if (safeOffset >= cached.length) {
      return MangaLatestChapterPage(
        items: const <MangaLatestChapter>[],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }
    final end = (safeOffset + safeLimit).clamp(0, cached.length).toInt();
    return MangaLatestChapterPage(
      items: List<MangaLatestChapter>.unmodifiable(
        cached.sublist(safeOffset, end),
      ),
      nextOffset: end,
      hasMore: end < cached.length,
    );
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaViewAllPage({
    int offset = 0,
  }) async {
    if (offset > 0) {
      return MangaLatestChapterPage(
        items: const <MangaLatestChapter>[],
        nextOffset: offset,
        hasMore: false,
      );
    }
    final section = await _latestMangaHomeSection();
    // Android 1.5.2's New Chapters View More requests page zero with 200 hits
    // and does not append another page on scroll. Leave the shelf cache alone.
    final items = await _loadLatestManga(
      section.indexName,
      hitsPerPage: _homeViewMoreHitsPerPage,
      viewAll: true,
    );
    return MangaLatestChapterPage(
      items: items,
      nextOffset: items.length,
      hasMore: false,
    );
  }

  Future<AnimeWitcherHomeSection> _latestMangaHomeSection() async {
    final sections = await _fetchOfficialHomeSections();
    for (final section in sections) {
      final type = section.type.trim().toLowerCase();
      final text = '${section.title} ${section.type} ${section.indexName}'
          .toLowerCase();
      if (type == 'manga_recent' ||
          text.contains('manga_recent') ||
          text.contains('فصول المانجا') ||
          text.contains('فصول جديدة')) {
        if (section.indexName.trim().isNotEmpty) return section;
        break;
      }
    }
    throw StateError('AnimeWitcher Manga recent home section is unavailable.');
  }

  Future<List<MangaLatestChapter>> _loadLatestManga(
    String index, {
    required int hitsPerPage,
    bool viewAll = false,
  }) async {
    final payload = await _algoliaQuery(
      index,
      query: '',
      page: 0,
      hitsPerPage: hitsPerPage,
      maxHitsPerPage: viewAll ? _homeViewMoreHitsPerPage : 100,
      attributes: <String>[
        'poster_url',
        'poster_url_aniList',
        'date',
        'objectID',
        'manga_id',
        'manga_name',
        'chapter_id',
        'chapter_name',
        'type',
        if (viewAll) 'title',
      ],
      throwOnFailure: true,
    );

    final items = <MangaLatestChapter>[];
    final seen = <String>{};
    final hits = _list(payload['hits']);
    for (final raw in viewAll ? hits.take(hitsPerPage) : hits) {
      final hit = _map(raw);
      if (hit.isEmpty) continue;
      final latest = mapAnimeWitcherRecentMangaHit(
        Map<String, Object?>.from(hit),
      );
      if (latest == null) continue;
      final key = '${latest.manga.url}|${latest.chapter.id}';
      if (seen.add(key)) items.add(latest);
    }
    return List<MangaLatestChapter>.unmodifiable(items);
  }

  AnimeWitcherHomeSection _officialHomeSection(dynamic raw) {
    final source = _map(raw);
    final rawHits =
        source['hits_per_page'] ?? source['hitsPerPage'] ?? source['limit'];
    final hits = rawHits is num
        ? rawHits.toInt()
        : int.tryParse(_text(rawHits)) ?? _previewSize;
    final rawOrder = source['order'];
    final order = rawOrder is num
        ? rawOrder.toInt()
        : int.tryParse(_text(rawOrder)) ?? (1 << 30);
    return AnimeWitcherHomeSection(
      title: _text(source['title']),
      type: _text(source['type']).trim().toLowerCase(),
      variant: _text(source['variant']).trim().toLowerCase(),
      indexName: _text(source['index_name'] ?? source['indexName']),
      searchText: _text(source['search_text'] ?? source['searchText']),
      hitsPerPage: hits > 0 ? hits : _previewSize,
      order: order,
      enabled: source['enabled'] == null ? true : source['enabled'] == true,
      autoScroll: source['auto_scroll'] == true || source['autoScroll'] == true,
    );
  }

  Future<List<AnimeWitcherHomeSection>> _fetchOfficialHomeSections() async {
    final now = DateTime.now();
    final cached = _officialHomeSectionsCache;
    if (cached != null && _officialHomeSectionsExpiresAt.isAfter(now)) {
      return cached;
    }
    final inFlight = _officialHomeSectionsRequest;
    if (inFlight != null) return inFlight;

    final request = () async {
      // The public 1.5.2 layout uses a second document in the same catalogue.
      var fields = await _firestoreDocumentFields('Settings/home_sections2');
      if (fields['sections'] is! List) {
        fields = await _firestoreDocumentFields('Settings/home_sections');
      }
      // `_firestoreDocumentFields` collapses HTTP/transport failures into an
      // empty map. Do not cache that result: retry and pull-to-refresh must
      // hit Firestore again as soon as connectivity is restored.
      if (fields['sections'] is! List) {
        throw StateError('AnimeWitcher home sections are unavailable.');
      }
      final sections = _list(fields['sections'])
          .map<AnimeWitcherHomeSection>(_officialHomeSection)
          .where(
            (section) =>
                section.enabled &&
                section.title.isNotEmpty &&
                (section.indexName.isNotEmpty ||
                    section.id == 'continue_watching'),
          )
          .toList();
      sections.sort((a, b) => a.order.compareTo(b.order));
      final result = List<AnimeWitcherHomeSection>.unmodifiable(sections);
      _officialHomeSectionsCache = result;
      _officialHomeSectionsExpiresAt = now.add(_homeSectionsTtl);
      return result;
    }();
    _officialHomeSectionsRequest = request;
    try {
      return await request;
    } finally {
      if (identical(_officialHomeSectionsRequest, request)) {
        _officialHomeSectionsRequest = null;
      }
    }
  }

  /// Read the configured order without loading its separate data sources.
  Future<List<AnimeWitcherHomeSection>> getHomeLayoutSections() =>
      _fetchOfficialHomeSections();

  bool _isNewsHomeSection(AnimeWitcherHomeSection section) =>
      section.id == 'news';

  AnimeWitcherHomeSection? _officialNewsSection(
    List<AnimeWitcherHomeSection> sections,
  ) {
    for (final section in sections) {
      if (_isNewsHomeSection(section)) return section;
    }
    return null;
  }

  bool _isLatestHomeSection(AnimeWitcherHomeSection section) {
    final text = '${section.title} ${section.type} ${section.indexName}'
        .toLowerCase();
    return section.type == 'recent' ||
        section.indexName.toLowerCase() == 'recent' ||
        RegExp(r'أحدث الحلقات|الحلقات الجديدة|آخر الحلقات|recent')
            .hasMatch(text);
  }

  _HomePlan _homePlanFromOfficial(AnimeWitcherHomeSection section) {
    return _HomePlan(
      index: section.indexName,
      query: _isLatestHomeSection(section) ? '' : section.searchText,
      recent: _isLatestHomeSection(section),
    );
  }

  Future<ProviderMediaPage> _loadHomePage(
    String sectionName, {
    int offset = 0,
    int limit = 30,
    bool throwOnFailure = false,
  }) async {
    await _refreshRemoteConstants();
    final sections = await _fetchOfficialHomeSections();
    AnimeWitcherHomeSection? official;
    for (final section in sections) {
      if (section.title == sectionName.trim()) {
        official = section;
        break;
      }
    }
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, _homeViewMoreHitsPerPage).toInt();
    if (official == null) {
      return ProviderMediaPage(
        items: const [],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      return ProviderMediaPage(
        items: const <MultimediaItem>[],
        nextOffset: safeOffset,
        hasMore: false,
      );
    }
    final plan = _homePlanFromOfficial(official);
    final pageNumber = safeOffset ~/ safeLimit;
    final isManga = official.id == 'most_viewed_manga';
    final isFeatured = official.type == 'carousel';
    final attributes = isManga
        ? _mangaCardAttributes
        : isFeatured
        ? _carouselAttributes
        : plan.recent
        ? _recentAttributes
        : _searchAttributes;
    // Exclude western animation only for the explicit ranked variant.
    final isRankedAnime =
        official.type == 'most_viewed_anime' ||
        official.variant == 'most_viewed';
    final payload = await _algoliaQuery(
      plan.index,
      query: plan.query,
      page: pageNumber,
      hitsPerPage: safeLimit,
      maxHitsPerPage: _homeViewMoreHitsPerPage,
      attributes: attributes,
      filters: isRankedAnime ? 'NOT tags:"$_animationTag"' : '',
      highlight: false, // Home rail cards do not consume highlighted copies.
      throwOnFailure: throwOnFailure,
    );
    final rawHits = _list(payload['hits']);
    final items = isManga
        ? _dedupeMangaSearchHits(rawHits)
        : await _dedupeHits(rawHits, recent: plan.recent, featured: isFeatured);
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final hasMore = nbPages > 0
        ? pageNumber + 1 < nbPages
        : rawHits.length >= safeLimit;
    return ProviderMediaPage(
      items: items,
      nextOffset: (pageNumber + 1) * safeLimit,
      hasMore: hasMore,
    );
  }

  @override
  bool get supportsUpcoming => true;

  /// Coming soon lists titles whose AnimeWitcher status is "not yet aired",
  /// matching the official Android drawer item "قادم قريبا":
  /// `Index.browse` on `series` with `details.state:"لم يتم بثه بعد"`.
  /// There is no Firestore fallback when browse fails.
  @override
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) async {
    const unairedStatus = 'لم يتم بثه بعد';
    final safeOffset = offset < 0 ? 0 : offset;
    const hitsPerPage = _comingSoonHitsPerPage;
    final pageNumber = safeOffset ~/ hitsPerPage;
    // Constants are shared by other routes; never cancel their refresh.
    await _refreshRemoteConstants();
    if (cancelToken?.cancelError case final cancellation?) {
      throw cancellation;
    }
    if (_algoliaBrowseApiKey.isEmpty) {
      throw StateError('AnimeWitcher catalog request failed.');
    }
    final filters = _filterGroup('details.state', const <String>[
      unairedStatus,
    ], 'OR');
    final payload = await _algoliaBrowseGet(
      index: 'series',
      appId: _algoliaAppId,
      apiKey: _algoliaBrowseApiKey,
      page: pageNumber,
      hitsPerPage: hitsPerPage,
      filters: filters,
      attributes: _comingSoonBrowseAttributes,
      throwOnFailure: true,
      cancelToken: cancelToken,
    );
    // Disposal may win after the HTTP body completes, before mapping it.
    if (cancelToken?.cancelError case final cancellation?) {
      throw cancellation;
    }
    return _mediaPageFromAlgolia(
      payload,
      pageNumber: pageNumber,
      hitsPerPage: hitsPerPage,
    );
  }

  Future<List<MultimediaItem>> getGlobalRanking(
    AnimeWitcherGlobalRanking ranking, {
    int limit = 100,
  }) async {
    final page = await getGlobalRankingPage(ranking, offset: 0, limit: limit);
    return page.items;
  }

  // Global ranking consumes cards and their first-viewport detail seeds,
  // never the full title document. Keep the complete containers so legacy
  // JSON strings and nested fields retain the same fallback behavior.
  static const _rankingCardFieldPaths = <String>[
    'objectID', 'anime_id', 'animeId', 'parent_anime_id', 'parentAnimeId',
    'series_id', 'seriesId', 'anime', 'series', 'doc_ref', 'docRef', 'id', 'path',
    'name', 'english_title', 'story', 'description', 'details', 'rating',
    'poster', 'poster_uri', 'cover_uri', 'poster_url_aniList', 'posterUrlAniList',
    'type', 'state', 'status', 'year', 'source', 'duration', 'tags', 'dubbed',
    'mal_id', 'malId', 'malID', 'aniList_id', 'anilist_id', 'aniListId', 'anilistId',
    'imdb_rate', 'imdbRate', 'imdb_score', 'imdbScore',
    'imdb_id', 'imdbId', 'imdbID',
  ];

  Future<ProviderMediaPage> getGlobalRankingPage(
    AnimeWitcherGlobalRanking ranking, {
    int offset = 0,
    int limit = animeWitcherRankingPageSize,
  }) async {
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, animeWitcherRankingPageSize).toInt();
    final filterField = ranking.filterField;
    final filterValue = ranking.filterValue;

    final structuredQuery = <String, dynamic>{
      'select': <String, dynamic>{
        'fields': <Map<String, dynamic>>[
          for (final path in _rankingCardFieldPaths)
            <String, dynamic>{'fieldPath': path},
        ],
      },
      'from': const <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': 'anime_list'},
      ],
      if (filterField != null && filterValue != null)
        'where': <String, dynamic>{
          'fieldFilter': <String, dynamic>{
            'field': <String, dynamic>{'fieldPath': filterField},
            'op': 'EQUAL',
            'value': <String, dynamic>{'stringValue': filterValue},
          },
        },
      'orderBy': const <Map<String, dynamic>>[
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': 'details.mal_rank'},
          'direction': 'ASCENDING',
        },
      ],
      if (safeOffset > 0) 'offset': safeOffset,
      'limit': safeLimit,
    };
    final raw = await _firestoreRestRunQueryIfOk(structuredQuery);
    if (raw == null) {
      throw StateError('AnimeWitcher ranking request failed.');
    }
    final firestoreHits = <Map<String, dynamic>>[];
    for (final rowRaw in raw) {
      final hit = _firestoreDocumentHit(_readHitMap(rowRaw)['document']);
      if (hit.isNotEmpty) firestoreHits.add(hit);
    }
    final items = await _dedupeHits(firestoreHits);
    return ProviderMediaPage(
      items: items,
      nextOffset: safeOffset + firestoreHits.length,
      hasMore: firestoreHits.length >= safeLimit,
    );
  }

  Future<ProviderNewsPage> _loadHomeNewsRail({
    int offset = 0,
    int limit = 10,
  }) async {
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      return const ProviderNewsPage(
        items: <NewsItem>[],
        nextOffset: 0,
        hasMore: false,
      );
    }
    final sections = await _fetchOfficialHomeSections();
    final official = _officialNewsSection(sections);
    final index = official?.indexName.trim().isNotEmpty == true
        ? official!.indexName.trim()
        : 'news';
    final safeOffset = offset < 0 ? 0 : offset;
    final safeLimit = limit.clamp(1, 50).toInt();
    final pageNumber = safeOffset ~/ safeLimit;

    final payload = await _algoliaQuery(
      index,
      query: '',
      page: pageNumber,
      hitsPerPage: safeLimit,
      attributes: _newsAttributes,
      throwOnFailure: true,
    );
    final rawHits = _list(payload['hits']);
    final items = _dedupeNews(rawHits);
    final nbPages = int.tryParse(_text(payload['nbPages'])) ?? 0;
    final hasMore = nbPages > 0
        ? pageNumber + 1 < nbPages
        : rawHits.length >= safeLimit;
    return ProviderNewsPage(
      items: items,
      nextOffset: (pageNumber + 1) * safeLimit,
      hasMore: hasMore,
    );
  }

  /// A title-scoped feed, not the global news list filtered on the device.
  /// The preview and full screen use the same fixed page size and cursor.
  Future<ProviderNewsPage> getAnimeNewsPage(
    String animeId, {
    int offset = 0,
  }) async {
    final id = animeId.trim();
    const empty = ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
    if (id.isEmpty) return empty;
    await _refreshRemoteConstants();
    if (!_isSearchActive) return empty;

    const size = animeWitcherRelatedNewsPageSize;
    final page = offset < 0 ? 0 : offset ~/ size;
    final payload = await _algoliaQuery(
      'news',
      page: page,
      hitsPerPage: size,
      filters: 'anime_id:${_quotedFilterValue(id)}',
      attributes: _newsAttributes,
      highlight: false,
      throwOnFailure: true,
    );
    final hits = _list(payload['hits']);
    final pageCount = int.tryParse(_text(payload['nbPages']));
    return ProviderNewsPage(
      items: _dedupeNews(hits)
          .where((article) => article.animeId == id)
          .toList(growable: false),
      nextOffset: (page + 1) * size,
      hasMore:
          hits.isNotEmpty &&
          (pageCount == null ? hits.length >= size : page + 1 < pageCount),
    );
  }

  Future<ProviderNewsPage> _loadNewsList() async {
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      return _loadNewsFromFirestore(limit: _newsFirestoreLimit);
    }
    if (_algoliaBrowseApiKey.isEmpty) {
      throw StateError('AnimeWitcher catalog request failed.');
    }
    final payload = await _algoliaQuery(
      'news',
      query: '',
      page: 0,
      hitsPerPage: _newsListHitsPerPage,
      maxHitsPerPage: _newsListHitsPerPage,
      attributes: _newsAttributes,
      apiKey: _algoliaBrowseApiKey,
      highlight: false,
      throwOnFailure: true,
    );
    final items = _dedupeNews(_list(payload['hits']));
    return ProviderNewsPage(
      items: items,
      nextOffset: items.length,
      hasMore: false,
    );
  }

  Future<ProviderNewsPage> _loadNewsFromFirestore({required int limit}) async {
    final raw = await _firestoreRestRunQuery(<String, dynamic>{
      'from': const <Map<String, dynamic>>[
        <String, dynamic>{'collectionId': 'news'},
      ],
      'orderBy': const <Map<String, dynamic>>[
        <String, dynamic>{
          'field': <String, dynamic>{'fieldPath': 'date_created'},
          'direction': 'DESCENDING',
        },
      ],
      'limit': limit,
    });
    final hits = <Map<String, dynamic>>[];
    for (final rowRaw in raw) {
      final hit = _firestoreDocumentHit(_readHitMap(rowRaw)['document']);
      if (hit.isNotEmpty) hits.add(hit);
    }
    return ProviderNewsPage(
      items: _dedupeNews(hits),
      nextOffset: hits.length,
      hasMore: false,
    );
  }

  @override
  Future<ProviderNewsPage> getHomeNewsPage({int offset = 0, int limit = 10}) {
    return _loadHomeNewsRail(offset: offset, limit: limit);
  }

  @override
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) async {
    if (offset > 0) {
      return ProviderNewsPage(
        items: const <NewsItem>[],
        nextOffset: offset,
        hasMore: false,
      );
    }
    return _loadNewsList();
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() => getOfficialHomeMedia();

  Future<Map<String, List<MultimediaItem>>> getOfficialHomeMedia({
    bool Function(String id)? includeSection,
  }) async {
    final configured = await _fetchOfficialHomeSections();
    final skippedRows = <String>{};
    final officialSections = <AnimeWitcherHomeSection>[];
    for (final section in configured) {
      if (!section.isMedia) continue;
      if (includeSection?.call(section.id) == false) {
        skippedRows.add(section.dataKey);
      } else {
        officialSections.add(section);
      }
    }
    if (officialSections.isEmpty) {
      return ProviderHomeFeed({}, skippedRows: skippedRows);
    }
    await _refreshRemoteConstants();
    if (!_isSearchActive) return const <String, List<MultimediaItem>>{};
    var failedSections = 0;
    final failedRows = <String>{};
    Object? firstError;
    StackTrace? firstStackTrace;
    final pages =
        await BoundedBatchScheduler.mapOrdered<
          AnimeWitcherHomeSection,
          ProviderMediaPage
        >(
          officialSections,
          maxConcurrent: _homeSectionConcurrency,
          mapper: (section) => _loadHomePage(
            section.title,
            limit: section.hitsPerPage.clamp(1, _previewSize).toInt(),
            throwOnFailure: true,
          ),
          onError: (section, error, stackTrace) {
            failedSections++;
            failedRows.add(section.dataKey);
            firstError ??= error;
            firstStackTrace ??= stackTrace;
            if (kDebugMode) {
              debugPrint(
                '[AnimeWitcher] Home section "${section.title}" failed: $error',
              );
            }
            return const ProviderMediaPage(
              items: <MultimediaItem>[],
              nextOffset: 0,
              hasMore: false,
            );
          },
        );
    BoundedBatchScheduler.throwIfBatchFailed(
      itemCount: officialSections.length,
      failureCount: failedSections,
      error: firstError,
      stackTrace: firstStackTrace,
    );
    final output = <String, List<MultimediaItem>>{};
    for (var i = 0; i < officialSections.length; i++) {
      final section = officialSections[i];
      // AnimeWitcher already treats "Trending" as the full-width hero carousel.
      // AnimeWitcher's backend marks the equivalent row as type=carousel.
      // Keep empty keys so a failed carousel does not promote another row into
      // the hero slot (home would then show that row twice).
      output[section.dataKey] = pages[i].items;
    }
    return ProviderHomeFeed(
      output,
      failedRows: failedRows,
      skippedRows: skippedRows,
    );
  }

  @override
  Future<MapEntry<String, List<MultimediaItem>>?>
  getLatestHomeEpisodes() async {
    await _refreshRemoteConstants();
    final sections = await _fetchOfficialHomeSections();
    final latest = sections.where((section) {
      return section.id == 'recent';
    }).firstOrNull;
    if (latest == null) return null;
    final page = await getHomeSectionPage(
      latest.title,
      limit: latest.hitsPerPage.clamp(1, _previewSize).toInt(),
    );
    return MapEntry(latest.title, page.items);
  }

  @override
  Future<List<MultimediaItem>> getHomeSection(String sectionName) async {
    return (await _loadHomePage(sectionName, limit: viewAllPageSize)).items;
  }

  @override
  Future<ProviderMediaPage> getHomeSectionPage(
    String sectionName, {
    int offset = 0,
    int limit = 30,
  }) {
    return _loadHomePage(
      sectionName,
      offset: offset,
      limit: limit,
      throwOnFailure: true,
    );
  }

  Map<String, dynamic> _mergeMaps(
    Map<String, dynamic> base,
    Map<String, dynamic> overlay,
  ) {
    final result = <String, dynamic>{...base};
    for (final entry in overlay.entries) {
      final value = entry.value;
      // Only scalars need the blank check. Stringifying a collection here
      // walks its nested metadata even though we keep the collection as-is.
      if (value == null ||
          (value is! Map && value is! List && _text(value).isEmpty)) {
        continue;
      }
      if (entry.key == 'details' && value is Map) {
        result['details'] = <String, dynamic>{
          ..._map(result['details']),
          ..._map(value),
        };
      } else {
        result[entry.key] = value;
      }
    }
    return result;
  }

  bool _isAlgoliaSeriesObject(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return false;
    if (json['hits'] is List) return false;
    if (json['fields'] is Map) return false;
    return _text(json['objectID'] ?? json['name'] ?? json['anime_id'])
        .isNotEmpty;
  }

  Future<Map<String, dynamic>> _fetchAnimeDocument(String animeId) async {
    final key = animeId.trim();
    if (key.isEmpty) return <String, dynamic>{};
    final cached = _animeDocumentCache[key];
    if (cached != null &&
        _animeDocumentExpiresAt[key]?.isAfter(DateTime.now()) == true) {
      return cached;
    }
    _animeDocumentCache.remove(key);
    _animeDocumentExpiresAt.remove(key);
    final inFlight = _animeDocumentRequests[key];
    if (inFlight != null) return inFlight;

    final request = () async {
      final result = await _getJsonResult(_firestoreUrl('anime_list/$key'));
      if (!result.reachedServer) {
        throw StateError('AnimeWitcher details request failed.');
      }
      final value = _firestoreFields(result.json['fields']);
      if (value.isEmpty) {
        throw StateError('AnimeWitcher anime was not found.');
      }
      _animeDocumentCache[key] = value;
      _animeDocumentExpiresAt[key] = DateTime.now().add(_detailDataTtl);
      return value;
    }();
    _animeDocumentRequests[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_animeDocumentRequests[key], request)) {
        _animeDocumentRequests.remove(key);
      }
    }
  }

  bool acceptsDetailsBatch(String projectId, String url) {
    final id = AnimeWitcherSyncIds.animeIdFromUrl(url);
    return projectId == _firestoreProjectId &&
        id != null &&
        id == _parseAnimeUrl(url).animeId.trim();
  }

  final _preparedCatalogReads = <String, Future<Map<String, dynamic>?>>{};

  /// Shares the public catalog portion with details, trailers and airing.
  void prepareDetailsBatch(String url, Future<Map<String, dynamic>?> fields) {
    final key = _parseAnimeUrl(url).animeId.trim();
    if (key.isNotEmpty) _preparedCatalogReads[key] = fields;
  }

  final _verifiedNativeCatalogueIdsBySource = Expando<NativeAnimeCatalogueIds>();

  Map<String, dynamic> _mergeDetailCatalogue(
    _AnimeRoute route,
    Map<String, dynamic> authoritative, {
    bool verifiedWork = true,
  }) {
    final merged = _mergeMaps(route.hit, authoritative);
    if (verifiedWork) {
      final ids = verifyNativeAnimeCatalogueIds(
        authoritative,
        _map(authoritative['details']),
      );
      if (ids != null) _verifiedNativeCatalogueIdsBySource[merged] = ids;
    }
    return merged;
  }

  Future<Map<String, dynamic>> _detailSource(String url) async {
    final route = _parseAnimeUrl(url);
    if (route.animeId.isEmpty) {
      throw StateError('AnimeWitcher anime id is missing');
    }
    final key = route.animeId.trim();
    final batch = _preparedCatalogReads.remove(key);
    final cached = _detailSourceCache[key];
    if (cached != null &&
        _detailSourceExpiresAt[key]?.isAfter(DateTime.now()) == true) {
      return cached;
    }
    _detailSourceCache.remove(key);
    _detailSourceExpiresAt.remove(key);
    final inFlight = _detailSourceRequests[key];
    if (inFlight != null) return inFlight;

    final request = () async {
      if (batch != null) {
        final document = _firestoreFields(await batch);
        if (document.isNotEmpty) {
          final source = _mergeDetailCatalogue(route, document);
          _detailSourceCache[key] = source;
          _detailSourceExpiresAt[key] = DateTime.now().add(_detailDataTtl);
          return source;
        }
      }
      await _refreshRemoteConstants();
      final algolia = await _algoliaSdkGet(
        appId: _algoliaAppId,
        apiKey: _algoliaApiKey,
        path: '/1/indexes/series/${Uri.encodeComponent(key)}',
      );
      if (_isAlgoliaSeriesObject(algolia)) {
        final canonicalId = _text(algolia!['objectID'] ?? algolia['anime_id']);
        final source = _mergeDetailCatalogue(
          route,
          algolia,
          verifiedWork: canonicalId == key,
        );
        _detailSourceCache[key] = source;
        _detailSourceExpiresAt[key] = DateTime.now().add(_detailDataTtl);
        return source;
      }
      final document = await _fetchAnimeDocument(key);
      final source = _mergeDetailCatalogue(route, document);
      if (source.isEmpty) {
        throw StateError('AnimeWitcher anime was not found');
      }
      _detailSourceCache[key] = source;
      _detailSourceExpiresAt[key] = DateTime.now().add(_detailDataTtl);
      return source;
    }();
    _detailSourceRequests[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_detailSourceRequests[key], request)) {
        _detailSourceRequests.remove(key);
      }
    }
  }

  @override
  void invalidateDetailCaches(String url) {
    final route = _parseAnimeUrl(url);
    // Trailer reads use the exact (untrimmed) path segment.
    _trailerVideoIdRequests.remove(route.animeId);
    final key = route.animeId.trim();
    if (key.isEmpty) return;
    // A forced Details refresh must not join older auxiliary reads.
    for (final source in [
      _detailSourceCache[key],
      _animeDocumentCache[key],
    ]) {
      if (source == null) continue;
      final group = source['franchise_id'];
      if (group is String) _nativeFranchiseRequests.remove(group);
      final malId = _malId(source);
      if (malId > 0) _aniZipEpisodeMappingRequests.remove(malId);
    }
    _preparedCatalogReads.remove(key);
    _detailsSeedCache.invalidate(key);
    _detailSourceCache.remove(key);
    _detailSourceExpiresAt.remove(key);
    _detailSourceRequests.remove(key);
    _animeDocumentCache.remove(key);
    _animeDocumentExpiresAt.remove(key);
    _animeDocumentRequests.remove(key);
    _episodeRecordCache.remove(key);
    _episodeRecordExpiresAt.remove(key);
    _episodeRecordRequests.remove(key);
  }

  /// Home's failed catalogue can reload without force-closing healthy
  /// streams on the shared transport. Refresh constants if no read is pending;
  /// the normal Home request and idle-socket recovery still run as usual.
  void prepareForHomeNetworkRetry() {
    _remoteConstantsExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  @override
  void prepareForNetworkRetry() {
    _remoteConstantsExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
    _remoteConstantsRequest = null;
    _officialHomeSectionsRequest = null;
    _nativeFranchiseRequests.clear();
    _animeListMalIdRequests.clear();
    _aniZipEpisodeMappingRequests.clear();
    _characterDocumentRequests.clear();
    _trailerVideoIdRequests.clear();
    _invalidateMangaCatalogRequests();
    resetStaleHttpClient(_dio);
  }

  double? _scoreFromHit(
    Map<String, dynamic> source,
    Map<String, dynamic> details,
    Map<String, dynamic> rating,
  ) {
    for (final raw in <dynamic>[
      details['mal_mean'],
      details['mal_score'],
      rating['rate'],
      source['score'],
    ]) {
      final value = raw is num ? raw.toDouble() : double.tryParse(_text(raw));
      if (value != null && value > 0) return value;
    }
    return null;
  }

  int? _durationFromHit(
    Map<String, dynamic> source,
    Map<String, dynamic> details,
  ) {
    for (final raw in <dynamic>[details['duration'], source['duration']]) {
      if (raw is num && raw.toInt() > 0) return raw.toInt();
      final match = RegExp(r'\d+')
          .firstMatch(normalizeLocalizedDigits(_text(raw)));
      final value = match == null ? 0 : int.tryParse(match.group(0)!) ?? 0;
      if (value > 0) return value;
    }
    return null;
  }

  final _detailsSeedCache = _NativeDetailsSeedCache();

  @visibleForTesting
  int get debugDetailSeedLegacyParentDecodes =>
      _detailsSeedCache._debugLegacyParentDecodes;

  /// Metadata-only preview; synchronous and never starts a network read.
  MultimediaItem? cachedDetailsSeed(MultimediaItem item) =>
      _detailsSeedCache.lookup(this, item);

  static final _plainSeedSyncMapType = <String, String>{}.runtimeType;
  static final _constSeedSyncMapType = const <String, String>{}.runtimeType;

  /// For speculative viewport admission only. A true result means no
  /// additional warmup read is useful; it does not promise mapping a seed
  /// cannot throw. Actual Details/preview opens must use cachedDetailsSeed.
  bool hasCachedDetailsSeed(MultimediaItem item) {
    if (runtimeType != AnimeWitcherNativeProvider ||
        _settings.runtimeType != SettingsRepository ||
        item.runtimeType != MultimediaItem ||
        item.episodes != null) {
      return cachedDetailsSeed(item) != null;
    }
    final sync = item.syncData;
    if (sync != null &&
        sync.runtimeType != _plainSeedSyncMapType &&
        sync.runtimeType != _constSeedSyncMapType) {
      return cachedDetailsSeed(item) != null;
    }
    return _detailsSeedCache.isReady(this, item);
  }

  /// Join an existing preview read, without starting new speculative IO.
  /// A just-opened detail route can race this against its full source.
  Future<MultimediaItem?>? pendingDetailsSeed(MultimediaItem item) =>
      _detailsSeedCache.pending(this, item);

  /// Loads only the first viewport, sharing visible-card prefetch reads.
  /// The returned item is a seed, not a replacement for full details.
  Future<MultimediaItem?> loadDetailsSeed(MultimediaItem item) async {
    await prefetchDetailsSeeds([item]);
    return cachedDetailsSeed(item);
  }

  /// Batches public native title summaries. No image bytes, account reads,
  /// episodes or secondary details sections are fetched on this path.
  Future<void> prefetchDetailsSeeds(Iterable<MultimediaItem> items) =>
      _detailsSeedCache.prefetch(this, items);

  @override
  Future<MultimediaItem> getDetails(String url) async {
    final route = _parseAnimeUrl(url);
    final source = await _detailSource(url);
    return _itemFromDetailsSource(url, route, source);
  }

  MultimediaItem _itemFromDetailsSource(
    String url,
    _AnimeRoute route,
    Map<String, dynamic> source,
  ) {
    final details = _map(source['details']);
    final title = _text(
      source['name'] ?? source['english_title'] ?? route.animeId,
    );
    final description = _decodeHtml(
      source['story'] ??
          source['description'] ??
          details['story'] ??
          details['description'],
    );
    final malId = _malId(source);
    final poster = _posterFromHit(source);
    final providerCover = _coverFromHit(source);
    // The same full-size ask the catalog's own hero makes: this URL carries a
    // thumbnail-sized rendition directive, and a details page draws it the
    // width of the window.
    final banner = providerCover.isNotEmpty
        ? storyblokAtStoredWidth(providerCover, maxWidth: storyblokBannerWidth)
        : poster;
    final rawNativeBanner = _text(source['cover_uri']);
    final syncData = <String, String>{
      nativeAnimePosterSyncKey: _nativePosterFromHit(
        source, _readHitMap(source['poster']),
      ),
      // Reuse the known true-cover rendition where possible; legacy
      // fallback may have moved a MAL URL behind a poster on some networks.
      nativeAnimeBannerSyncKey: rawNativeBanner.isEmpty
          ? ''
          : rawNativeBanner == providerCover
          ? banner
          : storyblokAtStoredWidth(rawNativeBanner, maxWidth: storyblokBannerWidth),
    };
    void putSync(String key, dynamic raw) {
      final value = _text(raw);
      if (value.isNotEmpty) syncData[key] = value;
    }

    if (malId > 0) {
      syncData['malId'] = '$malId';
      syncData['mal_id'] = '$malId';
    }
    // The catalog document carries `aniList_id`; without it the AniList-keyed
    // skip source (anime-skip.com) can never resolve the show.
    var aniListId = _firstText(source, const <String>[
      'aniList_id',
      'anilist_id',
      'aniListId',
      'anilistId',
    ]);
    if (aniListId.isEmpty) {
      aniListId = _firstText(details, const <String>[
        'aniList_id',
        'anilist_id',
        'aniListId',
        'anilistId',
      ]);
    }
    if (aniListId.isNotEmpty) {
      syncData['anilist'] = aniListId;
      syncData['anilistId'] = aniListId;
      syncData['anilist_id'] = aniListId;
    }
    var imdbId = _firstText(source, const <String>[
      'imdb_id',
      'imdbId',
      'imdbID',
    ]);
    if (imdbId.isEmpty) {
      imdbId = _firstText(details, const <String>[
        'imdb_id',
        'imdbId',
        'imdbID',
      ]);
    }
    if (imdbId.isNotEmpty) {
      syncData['imdbId'] = imdbId;
      syncData['imdb_id'] = imdbId;
      syncData['awImdbId'] = imdbId;
      final reconciled = _featuredIds(source, details);
      if (reconciled.imdbId == imdbId &&
          (reconciled.malId != null || reconciled.aniListId != null)) {
        syncData[nativeAnimeImdbSyncKey] = imdbId;
      }
    }
    final rating = _map(source['rating']);
    // Reuse normalized snapshots for readers that originally called _map.
    // Keep original typed-map alias access in the _readHitMap helpers below.
    final legacyStatistics = _map(source['statictes']);
    final statistics = legacyStatistics.isNotEmpty
        ? legacyStatistics
        : _map(source['statistics']);
    final studios = _list(details['studio']).isNotEmpty
        ? _list(details['studio'])
        : _list(details['studios']).isNotEmpty
        ? _list(details['studios'])
        : _text(details['studio']).isNotEmpty
        ? <dynamic>[details['studio']]
        : const <dynamic>[];
    putSync(
      'awEnglishTitle',
      details['english_title'] ?? source['english_title'],
    );
    putSync(
      'awStudio',
      studios
          .map((value) => _text(value))
          .where((value) => value.isNotEmpty)
          .join(', '),
    );
    putSync('awSource', details['source'] ?? source['source']);
    putSync('awSeason', details['season']);
    putSync('awSeasonName', details['season_name'] ?? details['seasonName']);
    putSync('awYear', details['year'] ?? _yearFromHit(source));
    putSync('awStartDate', details['start_date'] ?? details['startDate']);
    putSync('awEndDate', details['end_date'] ?? details['endDate']);
    putSync(
      'awState',
      details['state'] ??
          details['status'] ??
          source['state'] ??
          source['status'],
    );
    putSync(
      'awShowTime',
      source['show_time'] ??
          source['showTime'] ??
          details['show_time'] ??
          details['showTime'],
    );
    putSync('awEpisodes', details['eps_num'] ?? details['episodes']);
    putSync('awDuration', source['duration'] ?? details['duration']);
    final age = _text(
      details['age'] ?? details['age_rating'] ?? details['content_rating'],
    );
    putSync('awAge', age);
    putSync('awMalScore', details['mal_mean'] ?? details['mal_score']);
    putSync('awMalRank', details['mal_rank']);
    putSync(
      'awMalScoringUsers',
      details['mal_num_scoring_users'] ?? details['mal_scoring_users'],
    );
    // APK animations without a MAL score use the stored IMDb rating. Keep the
    // server value in syncData so the details UI can reproduce that fallback
    // without scraping IMDb or issuing a second metadata request.
    putSync(
      'awImdbScore',
      details['imdb_rate'] ??
          details['imdbRate'] ??
          details['imdb_score'] ??
          details['imdbScore'] ??
          source['imdb_rate'] ??
          source['imdbRate'] ??
          source['imdb_score'] ??
          source['imdbScore'],
    );
    // APK details score is `rating.rate`. Do not fall back to `average_rate`.
    putSync('awScore', rating['rate']);
    // Vote count is only shown when a real count field exists on the map.
    // APK details do not display a Witcher vote count; never invent one.
    putSync(
      'awScoreCount',
      rating['num'] ??
          rating['count'] ??
          rating['votes'] ??
          rating['num_scoring_users'],
    );
    putSync(
      'awReviewsClosed',
      source['reviews_closed'] ?? details['reviews_closed'],
    );
    putSync('awViews', source['views']);
    putSync(
      'awFavorites',
      statistics['fav_count'] ?? statistics['favorite_count'],
    );
    putSync('awType', source['type']);
    return MultimediaItem(
      title: title.isEmpty ? route.animeId : title,
      url: url,
      posterUrl: poster,
      fullPosterUrl: _highestQualityPosterFromHit(source),
      bannerUrl: banner.isEmpty ? null : banner,
      description: description.isEmpty ? null : description,
      contentType: _isMovieType(source['type'])
          ? MultimediaContentType.movie
          : MultimediaContentType.anime,
      provider: packageName,
      year: _yearFromHit(source),
      score: _scoreFromHit(source, details, rating),
      duration: _durationFromHit(source, details),
      status: _statusFromHit(source),
      tags: _stringList(source['tags']),
      contentRating: age.isEmpty ? null : age,
      imdbId: imdbId.isEmpty ? null : imdbId,
      syncData: syncData.isEmpty ? null : syncData,
      nativeCatalogueIds: _verifiedNativeCatalogueIdsBySource[source],
      source: 'AnimeWitcher',
      catalogType: _catalogTypeFromHit(source),
      isDubbed: _isDubbedHit(source),
    );
  }

  int _positiveInt(dynamic raw) {
    if (raw == null) return 0;
    // Native ints already represent the exact result of the decimal digit
    // parse below. Keep the web and every non-int/negative legacy path intact.
    if (!kIsWeb && raw is int && raw >= 0) return raw;
    final match = RegExp(r'\d+')
        .firstMatch(normalizeLocalizedDigits(_text(raw)));
    final value = match == null ? 0 : int.tryParse(match.group(0)!) ?? 0;
    return value > 0 ? value : 0;
  }

  // Cast metadata is public and independent of account preferences. Scope
  // cache and requests to this native provider instance, never account data.
  final _castCache = _AnimeWitcherCastCache();

  /// Legacy bounded/full-list callers retain their contract. The catalogue
  /// screen uses the cursor-paged API below, so it needn't fetch a full role.
  Future<List<Actor>> getAnimeCharacters(
    String animeId, {
    int limit = 50,
    String? role,
  }) => _castCache.readCast(this, animeId, role: role, limit: limit);

  Future<List<Actor>> getAnimeCharactersByRole(String animeId, String role) =>
      _castCache.readCast(this, animeId, role: role, limit: null);

  /// Twenty-four references per requested role, matching the APK's page.
  /// A null role keeps the two native role groups rather than mixing their
  /// offsets. Cursor boundaries follow the underlying Firestore document IDs,
  /// not the locally likes-sorted presentation or any missing summary.
  Future<AnimeWitcherCastPage> getAnimeCharacterPage(
    String animeId, {
    String? role,
    AnimeWitcherCastCursor? cursor,
    bool forceRefresh = false,
  }) => _castCache.readPage(
    this,
    animeId,
    role: role,
    cursor: cursor,
    forceRefresh: forceRefresh,
  );

  /// A warm strip can be painted immediately while page one is loading.
  List<Actor> cachedAnimeCharacterPreview(String animeId, {String? role}) =>
      _castCache.cachedPreview(animeId, role: role);

  @override
  Future<List<Actor>> getCast(String url) async {
    final route = _parseAnimeUrl(url);
    return _castCache.readCast(
      this,
      route.animeId,
      limit: animeWitcherAnimeCastStripFetchLimit,
    );
  }

  String _youtubeId(dynamic raw) {
    final source = raw is Map ? _map(raw) : <String, dynamic>{};
    final value = _text(
      source.isEmpty
          ? raw
          : source['id'] ??
                source['youtube_video_id'] ??
                source['youtubeVideoId'] ??
                source['url'],
    );
    if (value.isEmpty) return '';
    for (final pattern in <RegExp>[
      RegExp(
        r'youtube\.com/watch\?v=([A-Za-z0-9_-]{6,})',
        caseSensitive: false,
      ),
      RegExp(r'youtube\.com/embed/([A-Za-z0-9_-]{6,})', caseSensitive: false),
      RegExp(r'youtu\.be/([A-Za-z0-9_-]{6,})', caseSensitive: false),
      RegExp(r'youtube\.com/shorts/([A-Za-z0-9_-]{6,})', caseSensitive: false),
    ]) {
      final match = pattern.firstMatch(value);
      if (match != null) return match.group(1) ?? '';
    }
    return RegExp(r'^[A-Za-z0-9_-]{6,}$').hasMatch(value) ? value : '';
  }

  Future<String> _readTrailerVideoId(String animeId) async {
    final pending = _trailerVideoIdRequests[animeId];
    if (pending != null) return pending;
    // A rapidly reopened Details route can join the identical outstanding
    // public read. Never cache a completed result (including missing/error).
    final request = () async {
      final fields = await _firestoreDocumentFields(
        'anime_list/$animeId/details/anime_trailer',
      );
      if (fields.isEmpty) return '';
      return _youtubeId(
        fields['youtube_video_id'] ?? fields['youtubeVideoId'],
      );
    }();
    _trailerVideoIdRequests[animeId] = request;
    try {
      return await request;
    } finally {
      if (identical(_trailerVideoIdRequests[animeId], request)) {
        _trailerVideoIdRequests.remove(animeId);
      }
    }
  }

  @override
  Future<List<Trailer>> getTrailers(String url) async {
    final route = _parseAnimeUrl(url);
    if (route.animeId.isEmpty) return const <Trailer>[];
    final id = await _readTrailerVideoId(route.animeId);
    if (id.isEmpty) return const <Trailer>[];
    return <Trailer>[Trailer(url: 'https://www.youtube.com/watch?v=$id')];
  }

  Future<void> _loadMalIdBatch(List<int> ids) async {
    final requestedIds = ids.where((id) => id > 0).toSet();
    final resolver = _resolveAnimeByMalIds;
    if (requestedIds.isEmpty || resolver == null) return;

    // This is one public Firestore IN request for all ten related MAL IDs,
    // matching AnimeWitcher's RelatedAnimeFragment. Do not replace it
    // with an Algolia browse loop: mal_id is neither searchable nor facetable
    // in AnimeWitcher's index, so browsing turns one lookup into many pages.
    final hits = await resolver(requestedIds);

    final expiresAt = DateTime.now().add(_relatedDataTtl);
    for (final hit in hits) {
      final id = _malId(hit);
      if (id <= 0 || !requestedIds.contains(id)) continue;
      _animeByMalIdCache[id] = hit;
      _animeByMalIdExpiresAt[id] = expiresAt;
    }
  }

  Map<String, dynamic>? _cachedAnimeByMalId(int id) {
    final cached = _animeByMalIdCache[id];
    if (cached != null &&
        _animeByMalIdExpiresAt[id]?.isAfter(DateTime.now()) == true) {
      return cached;
    }
    _animeByMalIdCache.remove(id);
    _animeByMalIdExpiresAt.remove(id);
    return null;
  }

  Future<Map<int, Map<String, dynamic>>> _resolveMalIds(
    Iterable<int> rawIds,
  ) async {
    final ids = rawIds.where((id) => id > 0).toSet().toList(growable: false);
    if (ids.isEmpty) return <int, Map<String, dynamic>>{};

    final waits = <Future<void>>{};
    final missing = <int>[];
    for (final id in ids) {
      if (_cachedAnimeByMalId(id) != null) continue;
      final inFlight = _malIdResolutionRequests[id];
      if (inFlight != null) {
        waits.add(inFlight);
      } else {
        missing.add(id);
      }
    }
    final created = <MapEntry<List<int>, Future<void>>>[];
    for (var start = 0; start < missing.length; start += 10) {
      final end = (start + 10).clamp(0, missing.length).toInt();
      final batch = missing.sublist(start, end);
      final request = _loadMalIdBatch(batch);
      for (final id in batch) {
        _malIdResolutionRequests[id] = request;
      }
      waits.add(request);
      created.add(MapEntry<List<int>, Future<void>>(batch, request));
    }
    try {
      if (waits.isNotEmpty) await Future.wait(waits);
    } finally {
      for (final entry in created) {
        for (final id in entry.key) {
          if (identical(_malIdResolutionRequests[id], entry.value)) {
            _malIdResolutionRequests.remove(id);
          }
        }
      }
    }
    final output = <int, Map<String, dynamic>>{};
    for (final id in ids) {
      final cached = _cachedAnimeByMalId(id);
      if (cached != null) output[id] = cached;
    }
    return output;
  }

  /// Resolves AniList/MAL franchise ids to actual AnimeWitcher catalog items.
  /// Missing ids are omitted, so callers only expose titles this app can open.
  Future<Map<int, MultimediaItem>> resolveCatalogAnimeByMalIds(
    Iterable<int> rawIds,
  ) async {
    final hits = await _resolveMalIds(rawIds);
    final hideEcchi = hidesEcchiInDiscovery;
    return <int, MultimediaItem>{
      for (final entry in hits.entries)
        if (!hideEcchi || !_containsEcchiTag(_stringList(entry.value['tags'])))
          entry.key: _relatedItem(entry.value),
    };
  }

  /// Join only identical, still-running public group queries. Completed
  /// results stay uncached, and each caller projects its own live preferences.
  Future<List<dynamic>> _readNativeFranchiseGroup(String franchiseId) async {
    final pending = _nativeFranchiseRequests[franchiseId];
    if (pending != null) return pending;
    final request = _firestoreRestRunQueryOrThrow({
      // Franchise tiles and their detail seeds consume the same card fields
      // as rankings, plus the exact group identifier for result validation.
      'select': <String, dynamic>{
        'fields': <Map<String, dynamic>>[
          for (final path in _rankingCardFieldPaths)
            <String, dynamic>{'fieldPath': path},
          <String, dynamic>{'fieldPath': 'franchise_id'},
        ],
      },
      'from': [
        {'collectionId': 'anime_list'},
      ],
      'where': {
        'fieldFilter': {
          'field': {'fieldPath': 'franchise_id'},
          'op': 'EQUAL',
          'value': {'stringValue': franchiseId},
        },
      },
    });
    _nativeFranchiseRequests[franchiseId] = request;
    try {
      return await request;
    } finally {
      if (identical(_nativeFranchiseRequests[franchiseId], request)) {
        _nativeFranchiseRequests.remove(franchiseId);
      }
    }
  }

  /// Original 1.5.2 related works are the Firestore franchise, not the
  /// `related_anime_ids` list (which is sorted by relation type).
  /// Null means the catalogue record has no franchise key.
  Future<List<MultimediaItem>?> getNativeFranchiseWorks(String url) async {
    final id = AnimeWitcherSyncIds.animeIdFromUrl(url);
    if (id == null || id != _parseAnimeUrl(url).animeId.trim()) return null;

    String franchiseIdOf(Map<String, dynamic> document) {
      final value = document['franchise_id'];
      // Firestore equality is exact; only use trim to reject blank keys.
      return value is String && value.trim().isNotEmpty ? value : '';
    }

    final source = await _detailSource(url);
    var franchiseId = franchiseIdOf(source);
    if (franchiseId.isEmpty) {
      // The Algolia detail projection may be usable yet omit this field.
      // Reuse the public catalogue document cache before falling back.
      franchiseId = franchiseIdOf(await _fetchAnimeDocument(id));
    }
    if (franchiseId.isEmpty) return null;

    final rows = await _readNativeFranchiseGroup(franchiseId);
    // Firestore orderBy excludes documents missing the field. Read the
    // exact group once and sort locally so undated works are not lost.
    final items = <MultimediaItem>[];
    for (final row in rows) {
      final document = _map(_map(row)['document']);
      final documentId = _lastPathSegment(_text(document['name'])).trim();
      final hit = _firestoreDocumentHit(document);
      if (documentId.isEmpty ||
          franchiseIdOf(hit) != franchiseId ||
          _firstText(hit, const ['name', 'english_title']).isEmpty) {
        continue;
      }
      // The document owns the playable route, even if a legacy field
      // still contains a different object or index identifier.
      hit['anime_id'] = documentId;
      items.add(_relatedItem(hit));
    }
    return orderFranchiseWorks(_filterEcchiItems(items));
  }

  String _relationType(dynamic raw) {
    final value = _text(raw).replaceAll(RegExp(r'[\s-]+'), '_').toUpperCase();
    return value.isEmpty ? 'OTHER' : value;
  }

  String _relationLabel(String type) {
    const labels = <String, String>{
      'PREQUEL': 'السابق',
      'SEQUEL': 'التالي',
      'PARENT': 'القصة الرئيسية',
      'PARENT_STORY': 'القصة الرئيسية',
      'FULL_STORY': 'القصة الرئيسية',
      'SIDE_STORY': 'قصة جانبية',
      'SPIN_OFF': 'عمل مشتق',
      'ALTERNATIVE': 'نسخة بديلة',
      'ALTERNATIVE_VERSION': 'نسخة بديلة',
      'SUMMARY': 'ملخص',
      'COMPILATION': 'تجميعة',
      'ADAPTATION': 'اقتباس',
      'CHARACTER': 'عمل مرتبط بالشخصيات',
      'SOURCE': 'المصدر',
      'OTHER': 'اخري',
    };
    return labels[type] ?? 'اخري';
  }

  int _relationPriority(String type) {
    const priorities = <String, int>{
      'PREQUEL': 0,
      'SEQUEL': 1,
      'PARENT': 2,
      'PARENT_STORY': 2,
      'FULL_STORY': 2,
      'SIDE_STORY': 3,
      'SPIN_OFF': 4,
      'ALTERNATIVE': 5,
      'ALTERNATIVE_VERSION': 5,
      'SUMMARY': 6,
      'COMPILATION': 7,
      'OTHER': 8,
      'CHARACTER': 9,
      'SOURCE': 10,
      'ADAPTATION': 10,
    };
    return priorities[type] ?? 8;
  }

  List<_RelatedCandidate> _officialRelations(Map<String, dynamic> source) {
    final details = _map(source['details']);
    dynamic raw =
        source['related_anime_ids'] ??
        source['relatedAnimeIds'] ??
        source['related_anime'] ??
        source['relatedAnime'] ??
        details['related_anime_ids'] ??
        details['relatedAnimeIds'] ??
        details['related_anime'];
    if (raw is String) {
      final text = raw;
      try {
        raw = jsonDecode(text);
      } catch (_) {
        raw = text
            .split(RegExp(r'[\s,|]+'))
            .where((value) => value.isNotEmpty)
            .toList();
      }
    }
    final current = _malId(source);
    final output = <_RelatedCandidate>[];
    final seen = <int>{};
    for (final entry in _list(raw)) {
      final item = entry is Map
          ? _map(entry)
          : <String, dynamic>{'mal_id': entry};
      final id = _positiveInt(
        item['mal_id'] ?? item['malId'] ?? item['idMal'] ?? item['malID'],
      );
      if (id <= 0 || id == current || !seen.add(id)) continue;
      final type = _relationType(
        item['relation_type'] ??
            item['relationType'] ??
            item['type'] ??
            item['relation'],
      );
      output.add(_RelatedCandidate(id, type, _relationLabel(type)));
    }
    output.sort(
      (a, b) => _relationPriority(a.type).compareTo(_relationPriority(b.type)),
    );
    return output;
  }

  MultimediaItem _relatedItem(
    Map<String, dynamic> hit, {
    String? relationType,
    String? relationLabel,
  }) {
    final item = _mapHit(hit);
    final startDate = _text(_map(hit['details'])['start_date']);
    return MultimediaItem(
      title: item.title,
      url: item.url,
      posterUrl: item.posterUrl,
      fullPosterUrl: item.fullPosterUrl,
      bannerUrl: item.bannerUrl,
      description: item.description,
      contentType: item.contentType,
      provider: packageName,
      year: item.year ?? franchiseAirDate(startDate)?.year,
      status: item.status,
      tags: item.tags,
      relationType: relationType,
      relationLabel: relationLabel,
      source: 'AnimeWitcher',
      catalogType: item.catalogType,
      isDubbed: item.isDubbed,
      syncData: startDate.isEmpty
          ? item.syncData
          : {...?item.syncData, franchiseStartDateKey: startDate},
    );
  }

  Future<List<MultimediaItem>> _relatedItemsFrom(
    List<_RelatedCandidate> relations,
  ) async {
    if (relations.isEmpty) return const <MultimediaItem>[];
    final resolved = await _resolveMalIds(relations.map((item) => item.malId));
    final output = <MultimediaItem>[];
    for (final relation in relations) {
      final hit = resolved[relation.malId];
      if (hit == null) continue;
      output.add(
        _relatedItem(
          hit,
          relationType: relation.type,
          relationLabel: relation.label,
        ),
      );
    }
    return _filterEcchiItems(output);
  }

  @override
  Future<RelatedAnimePage> getRelatedPage(
    String url, {
    bool includeAll = false,
  }) async {
    final source = await _detailSource(url);
    final relations = _officialRelations(source);
    if (relations.isEmpty) {
      return const RelatedAnimePage(items: <MultimediaItem>[]);
    }
    final preview = includeAll
        ? relations
        : relations.length > animeWitcherExtraTabPreviewSlots
        ? relations
              .take(animeWitcherExtraTabPreviewItemsWhenMore)
              .toList(growable: false)
        : relations;
    final items = await _relatedItemsFrom(preview);
    return RelatedAnimePage(
      items: items,
      hasMore:
          !includeAll && relations.length > animeWitcherExtraTabPreviewSlots,
    );
  }

  @override
  Future<List<MultimediaItem>> getRelated(String url) async {
    return (await getRelatedPage(url)).items;
  }

  Future<SimilarAnimePage> _animeWitcherRecommendationsPage(
    String animeId,
    Map<String, dynamic> source, {
    required bool includeAll,
  }) async {
    final currentAnimeId = animeId.trim().isNotEmpty
        ? animeId.trim().toLowerCase()
        : _animeIdFromHit(source).trim().toLowerCase();
    final tags = _stringList(source['tags']);
    if (tags.isEmpty) {
      return const SimilarAnimePage(items: <MultimediaItem>[]);
    }
    await _refreshRemoteConstants();
    if (!_isSearchActive) {
      throw const AnimeWitcherSearchDisabledException(
        animeWitcherSimilarSearchDisabledMessage,
      );
    }
    final hideEcchi = _isEcchiHidden();
    final ecchiMemo = hideEcchi ? <String, bool>{} : null;
    final hitsPerPage = includeAll
        ? _similarAllHitsPerPage
        : _similarHitsPerPage;
    final hits = <Map<String, dynamic>>[];
    final seenIds = <String>{};
    var page = 0;
    while (true) {
      final payload = await _algoliaQuery(
        'series_similar',
        query: tags.join(' '),
        page: page,
        hitsPerPage: hitsPerPage,
        maxHitsPerPage: hitsPerPage,
        attributes: _similarAttributes,
        highlight: false, // Similar cards render raw fields, not match markup.
      );
      var pageHitCount = 0;
      for (final raw in _list(payload['hits'])) {
        pageHitCount++;
        final hit = _map(raw);
        if (hit.isEmpty) continue;
        final hitAnimeId = _animeIdFromHit(hit).trim().toLowerCase();
        if (hitAnimeId.isEmpty ||
            hitAnimeId == currentAnimeId ||
            !seenIds.add(hitAnimeId)) {
          continue;
        }
        if (hideEcchi && _containsEcchiTag(_stringList(hit['tags']), memo: ecchiMemo)) {
          continue;
        }
        hits.add(hit);
      }
      if (!includeAll) break;
      page += 1;
      final nbPages = (payload['nbPages'] as num?)?.toInt() ?? 0;
      if (pageHitCount == 0 ||
          (nbPages > 0 && page >= nbPages) ||
          page >= _similarAllMaxPages) {
        break;
      }
    }

    final output = <MultimediaItem>[];
    final seenUrls = <String>{};
    for (final hit in hits) {
      final item = _relatedItem(hit);
      if (!seenUrls.add(item.url)) continue;
      output.add(item);
    }
    final filtered = _filterEcchiItems(output);
    if (!includeAll && filtered.length > animeWitcherExtraTabPreviewSlots) {
      return SimilarAnimePage(
        items: filtered
            .take(animeWitcherExtraTabPreviewItemsWhenMore)
            .toList(growable: false),
        hasMore: true,
      );
    }
    return SimilarAnimePage(items: filtered);
  }

  @override
  Future<SimilarAnimePage> getRecommendationsPage(
    String url, {
    bool includeAll = false,
  }) async {
    final route = _parseAnimeUrl(url);
    final source = await _detailSource(url);
    return _animeWitcherRecommendationsPage(
      route.animeId,
      source,
      includeAll: includeAll,
    );
  }

  @override
  Future<List<MultimediaItem>> getRecommendations(String url) async {
    return (await getRecommendationsPage(url)).items;
  }

  int _normalizeUnixSeconds(dynamic raw) {
    if (raw == null) return 0;
    // Numeric values already have a nonempty decimal representation.
    // Reuse one immutable string trim, but preserve the exact old sequence
    // of text observations for every non-string, non-numeric legacy value.
    final text = raw is String ? raw.trim() : null;
    if (raw is! num && (text ?? _text(raw)).isEmpty) return 0;
    double? value = raw is num
        ? raw.toDouble()
        : double.tryParse(text ?? _text(raw));
    if (value == null) {
      final date = DateTime.tryParse(text ?? _text(raw));
      if (date != null) value = date.millisecondsSinceEpoch / 1000;
    }
    if (value == null ||
        !value.isFinite ||
        value <= 0 ||
        value > 253402300799999) {
      return 0;
    }
    if (value > 100000000000) value /= 1000;
    return value.floor();
  }

  int _nextEpisodeTimestamp(Map<String, dynamic> source) {
    return _normalizeUnixSeconds(
      source['nextEpTimeInSec'] ??
          source['next_ep_time_in_sec'] ??
          source['nextEpisodeTime'] ??
          source['next_episode_time'] ??
          source['nextAiringAt'] ??
          source['airingAt'],
    );
  }

  NextAiring? _broadcastAiringFromHit(
    Map<String, dynamic> source,
    Map<String, dynamic> details,
  ) {
    // The existing schedule page may carry the same optional deadline as the
    // details endpoint. Never fetch detail pages to populate the grid.
    for (final fields in [source, details]) {
      for (final key in _nextEpisodeTimeFields) {
        final value = fields[key];
        if (value == null) continue;
        final seconds = _normalizeUnixSeconds(value);
        if (airingInstantFromUnixTime(seconds) != null) {
          // A series row does not necessarily name the upcoming episode.
          return NextAiring(episode: 0, unixTime: seconds);
        }
      }
    }
    return null;
  }

  @override
  Future<NextAiring?> getNextAiring(String url) async {
    final source = await awaitWithTimeout(_detailSource(url));
    if (source == null || source.isEmpty) return null;
    if (_statusFromHit(source) == ShowStatus.completed) return null;
    final unixTime = _nextEpisodeTimestamp(source);
    if (unixTime <= 0) return null;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (unixTime < now - 5 * 60) return null;

    // The countdown does not depend on loading the episode list. Keep an
    // optional episode hint only when AnimeWitcher already exposes one in the
    // detail payload; the UI only needs the airing timestamp.
    var latest = 0;
    for (final raw in <dynamic>[
      source['episode_id'],
      source['episode'],
      source['latest_episode'],
      source['last_episode'],
    ]) {
      final value = _positiveInt(raw);
      if (value > latest) latest = value;
    }
    return NextAiring(episode: latest > 0 ? latest + 1 : 0, unixTime: unixTime);
  }

  String _localizedEpisodeTitle(dynamic raw) {
    if (raw is String) return _decodeHtml(raw);
    // Non-map aliases (typically absent) cannot produce a localized title.
    // Avoid allocating an empty map and decoding eight null locale values.
    if (raw is! Map) return '';
    // Ordinary decoded locale maps containing only strings/null need no
    // second normalization. Keep the original copying/string-key semantics
    // for custom maps and complex/non-string legacy locale values.
    final source =
        raw is Map<String, dynamic> &&
            raw.runtimeType == _plainEpisodeMapType &&
            raw.values.every((value) => value == null || value is String)
        ? raw
        : _map(raw);
    if (source.isEmpty) return '';
    for (final key in const <String>[
      'ar',
      'ar-SA',
      'ar_SA',
      'arabic',
      'translated',
      'value',
      'title',
      'name',
    ]) {
      final rawValue = source[key];
      if (rawValue == null) continue;
      final value = _decodeHtml(rawValue);
      if (value.isNotEmpty) return value;
    }
    for (final value in source.values) {
      if (value == null) continue;
      final text = _decodeHtml(value);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  bool _isGenericEpisodeTitle(String value) => isGenericEpisodeTitle(value);

  bool _hasFinalEpisodeSuffix(String value) => hasFinalEpisodeSuffix(value);

  String _episodeTitle(Map<String, dynamic> source) {
    for (final key in const <String>[
      'title_translated',
      'titleTranslated',
      'title_ar',
      'titleAr',
      'arabic_title',
      'arabicTitle',
      'title_en',
      'titleEn',
      'title_english',
      'titleEnglish',
      'english_title',
      'englishTitle',
      'episode_title',
      'episodeTitle',
      'title',
    ]) {
      final title = _localizedEpisodeTitle(source[key]);
      if (title.isNotEmpty && !_isGenericEpisodeTitle(title)) return title;
    }
    // Never fall back to the AnimeWitcher `name` field here. That value is the
    // primary list label (الحلقة X / مترجم / مدبلج) and is stored on
    // Episode.serverName so AniZip artwork enrichment cannot rewrite it.
    return '';
  }

  int _episodeNumberFromId(String id) {
    final normalized = normalizeLocalizedDigits(id.trim());
    if (normalized.isEmpty) return 0;
    final explicit = RegExp(
      r'(?:episode|ep|الحلقة|حلقه|حلقة)[^0-9]*(\d+)$',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (explicit != null) return int.tryParse(explicit.group(1)!) ?? 0;
    final numeric = RegExp(r'^\d+$').firstMatch(normalized);
    return numeric == null ? 0 : int.tryParse(numeric.group(0)!) ?? 0;
  }

  num? _catalogEpisodeNumber(Map<String, dynamic> source, String? badge) {
    final numeric = _serverEpisodeNumberText(source);
    if (numeric != null) {
      return num.tryParse(
        normalizeLocalizedDigits(numeric.trim())
            .replaceAll(',', '.')
            .replaceAll('٫', '.'),
      );
    }
    if (badge?.trim().isNotEmpty == true) {
      return episodeNumberFromGenericLabel(badge);
    }
    final fromId = _episodeNumberFromId(_text(source['episode_id']));
    return fromId > 0 ? fromId : null;
  }

  DubStatus _episodeDubStatus(String serverName) {
    final label = serverName.trim();
    if (label == 'مدبلج' || label == 'مدبلجة') return DubStatus.dubbed;
    if (label == 'مترجم' || label == 'مترجمة') return DubStatus.subbed;
    return DubStatus.none;
  }

  _EpisodeRecord _episodeRecord(
    Map<String, dynamic> source, {
    required String fallbackId,
    required int fallbackNumber,
    String? introDocumentId,
    AnimeWitcherEpisodeIntro? intro,
  }) {
    var id = _text(source['doc_id'] ?? source['id'] ?? source['episode_id']);
    if (id.isEmpty) id = fallbackId;
    final serverName =
        (source['name'] ?? source['episode_name'] ?? source['episodeName'])
            ?.toString() ??
        '';
    final serverNumber = _serverEpisodeNumber(source);
    // AnimeWitcher's numeric field is authoritative, including an explicit 0
    // for movie/variant entries such as translated and dubbed versions. Never
    // replace an explicit server value with a list index, document id, or a
    // number parsed from the title. If the numeric field is genuinely absent,
    // the document id is the same server-side episode identity used by the
    // original AnimeWitcher implementation; use it only as a last resort.
    final number = serverNumber ?? _episodeNumberFromId(id);
    final image = _text(
      source['thumb_uri'] ??
          source['image'] ??
          source['image_url'] ??
          source['poster'],
    );
    final isFiller = _isTruthy(
      source['filler'] ?? source['is_filler'] ?? source['isFiller'],
    );
    return _EpisodeRecord(
      id: id,
      hasIntroDocument: introDocumentId != null && id == introDocumentId,
      intro: intro,
      number: number,
      serverNumber: _serverEpisodeNumberText(source),
      sortOrder: (() {
        final sourceOrder = _episodeSortOrder(source);
        return sourceOrder > 0 ? sourceOrder : fallbackNumber;
      })(),
      title: _episodeTitle(source),
      serverName: serverName,
      image: image,
      isFiller: isFiller,
      isFinal: _hasFinalEpisodeSuffix(serverName),
      dubStatus: _episodeDubStatus(serverName),
    );
  }

  String? _serverEpisodeNumberText(Map<String, dynamic> source) {
    for (final key in const [
      'episode_number',
      'episodeNumber',
      'episode',
      'ep',
      'number',
    ]) {
      final value = source[key];
      // A native int already stringifies to the exact signed decimal text
      // accepted by the display validator. Preserve web and all other inputs.
      final raw = !kIsWeb && value is int
          ? value.toString()
          : rawEpisodeNumberForDisplay(value);
      if (raw != null) return raw;
    }
    return null;
  }

  int? _serverEpisodeNumber(Map<String, dynamic> source) {
    for (final key in const <String>[
      'episode_number',
      'episodeNumber',
      'episode',
      'ep',
      'number',
    ]) {
      if (!source.containsKey(key)) continue;
      final raw = source[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      final text = normalizeLocalizedDigits(_text(raw).trim());
      if (RegExp(r'^-?\d+$').hasMatch(text)) return int.tryParse(text);
    }
    return null;
  }

  int _episodeSortOrder(Map<String, dynamic> source) {
    for (final key in const <String>['sortOrder', 'sort_order', 'sort']) {
      final value = _positiveInt(source[key]);
      if (value > 0) return value;
    }
    return 0;
  }

  // Both canonical ListDocuments wrappers and decoded summary rows are
  // read-only. Ordinary string-key JSON maps already have the semantics of
  // _map's normalized output. Preserve legacy/custom-map normalization.
  static final _plainEpisodeMapType = <String, dynamic>{}.runtimeType;

  Map<String, dynamic> _readEpisodeMap(dynamic raw) =>
      raw is Map<String, dynamic> && raw.runtimeType == _plainEpisodeMapType
      ? raw
      : _map(raw);

  Future<List<_EpisodeRecord>> _fetchEpisodeSummary(String animeId) async {
    final path = 'anime_list/$animeId/episodes_summery/summery';
    final result = await _getJsonResult(_firestoreUrl(path));
    if (!result.reachedServer) {
      throw StateError('AnimeWitcher episode summary request failed.');
    }
    final fields = _firestoreFields(result.json['fields']);
    if (fields.isEmpty) return const <_EpisodeRecord>[];
    final rawEpisodes = _list(fields['episodes']);
    if (rawEpisodes.isEmpty) return const <_EpisodeRecord>[];
    final output = <_EpisodeRecord>[];
    for (var i = 0; i < rawEpisodes.length; i++) {
      final source = _readEpisodeMap(rawEpisodes[i]);
      output.add(
        _episodeRecord(
          source,
          fallbackId: '${i + 1}'.padLeft(3, '0'),
          fallbackNumber: i + 1,
        ),
      );
    }
    return output;
  }

  // Only these remote fields feed _episodeRecord for a collection document.
  // Skip recursive decoding for maps and lists that the catalog never uses.
  static const _episodeCollectionFieldNames = <String>{
    'doc_id',
    'id',
    'episode_id',
    'name',
    'episode_name',
    'episodeName',
    'episode_number',
    'episodeNumber',
    'episode',
    'ep',
    'number',
    'sortOrder',
    'sort_order',
    'sort',
    'title_translated',
    'titleTranslated',
    'title_ar',
    'titleAr',
    'arabic_title',
    'arabicTitle',
    'title_en',
    'titleEn',
    'title_english',
    'titleEnglish',
    'english_title',
    'englishTitle',
    'episode_title',
    'episodeTitle',
    'title',
    'thumb_uri',
    'image',
    'image_url',
    'poster',
    'filler',
    'is_filler',
    'isFiller',
  };

  // ListDocuments may omit unused fields at the source. Keep the complete
  // intro map separately from the card decoder, and use the same mask on
  // every page so continuation tokens remain valid.
  static final _episodeCollectionMaskQuery = <String>[
    ..._episodeCollectionFieldNames,
    'intro',
  ].map((field) => 'mask.fieldPaths=${Uri.encodeQueryComponent(field)}').join('&');

  Map<String, dynamic> _episodeCollectionFields(dynamic raw) =>
      <String, dynamic>{
        for (final entry in _readHitMap(raw).entries)
          if (_episodeCollectionFieldNames.contains(entry.key))
            entry.key: _firestoreValue(entry.value),
      };

  Future<({List<_EpisodeRecord> records, bool reachedServer})>
  _fetchEpisodeCollection(String animeId) async {
    final output = <_EpisodeRecord>[];
    String nextToken = '';
    final seenTokens = <String>{};
    var reachedServer = false;
    final collectionUrl =
        '${_firestoreUrl('anime_list/$animeId/episodes')}?pageSize=1000&$_episodeCollectionMaskQuery';
    for (var page = 0; page < 20; page++) {
      var url = collectionUrl;
      if (nextToken.isNotEmpty) {
        url += '&pageToken=${Uri.encodeQueryComponent(nextToken)}';
      }
      final result = await _getJsonResult(url);
      if (!result.reachedServer) break;
      reachedServer = true;
      final documents = _list(result.json['documents']);
      for (final rawDocument in documents) {
        final document = _readEpisodeMap(rawDocument);
        final wireFields = _readHitMap(document['fields']);
        final fields = _episodeCollectionFields(wireFields);
        final documentId = _literalDocumentId(_text(document['name']));
        var id = _text(fields['doc_id']);
        if (id.isEmpty) id = documentId;
        output.add(
          _episodeRecord(
            fields,
            fallbackId: id.isEmpty
                ? '${output.length + 1}'.padLeft(3, '0')
                : id,
            fallbackNumber: output.length + 1,
            introDocumentId: documentId,
            intro: readAnimeWitcherIntro(wireFields['intro']),
          ),
        );
      }
      final token = _text(result.json['nextPageToken']);
      if (token.isEmpty || !seenTokens.add(token)) break;
      nextToken = token;
    }
    return (records: output, reachedServer: reachedServer);
  }

  Future<List<_EpisodeRecord>> _episodeRecords(String animeId) async {
    final key = animeId.trim();
    if (key.isEmpty) return const <_EpisodeRecord>[];
    final cached = _episodeRecordCache[key];
    if (cached != null &&
        _episodeRecordExpiresAt[key]?.isAfter(DateTime.now()) == true) {
      return cached;
    }
    _episodeRecordCache.remove(key);
    _episodeRecordExpiresAt.remove(key);
    final inFlight = _episodeRecordRequests[key];
    if (inFlight != null) return inFlight;

    final request = () async {
      // AnimeWitcher uses the canonical episode collection as the source of
      // truth. The summary document is only a compatibility fallback because
      // it can contain stale or locally reset number values.
      final collection = await _fetchEpisodeCollection(key);
      var records = collection.records;
      if (records.isEmpty) {
        try {
          records = await _fetchEpisodeSummary(key);
        } catch (_) {
          if (!collection.reachedServer) rethrow;
        }
      }
      // Keep one record per AnimeWitcher identity: anime id + episode number.
      // This prevents a malformed duplicate document from producing two cards
      // for the same episode while preserving the first source record.
      int orderOf(_EpisodeRecord record) => record.sortOrder > 0
          ? record.sortOrder
          : (record.number > 0 ? record.number : 0);
      final unique = <String, _EpisodeRecord>{};
      var strictlyOrdered = true;
      int? previousOrder;
      for (final record in records) {
        // Identity is the AnimeWitcher document, not the number. This preserves
        // separate number=0 movie variants such as translated/dubbed entries.
        unique.putIfAbsent(record.id, () {
          if (strictlyOrdered) {
            final order = orderOf(record);
            final previous = previousOrder;
            if (previous != null && order <= previous) {
              strictlyOrdered = false;
            }
            previousOrder = order;
          }
          return record;
        });
      }

      final normalized = unique.values.toList(growable: false);
      // A tie must still take the original sort path: List.sort is not stable.
      // Strictly increasing keys already have the only possible sorted order.
      if (!strictlyOrdered) {
        normalized.sort((a, b) => orderOf(a).compareTo(orderOf(b)));
      }
      final cachedRecords = List<_EpisodeRecord>.unmodifiable(normalized);
      _episodeRecordCache[key] = cachedRecords;
      _episodeRecordExpiresAt[key] = DateTime.now().add(_episodeDataTtl);
      return cachedRecords;
    }();
    _episodeRecordRequests[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_episodeRecordRequests[key], request)) {
        _episodeRecordRequests.remove(key);
      }
    }
  }

  int _debugEpisodeAnimeIdEncodes = 0;

  @visibleForTesting
  int get debugEpisodeAnimeIdEncodes => _debugEpisodeAnimeIdEncodes;

  String _episodeUrlPrefix(String animeId) {
    assert(() {
      _debugEpisodeAnimeIdEncodes++;
      return true;
    }());
    return '${safeEncodeUriComponent(animeId)}|';
  }

  @override
  Future<List<Episode>> getEpisodes(String url) async {
    final route = _parseAnimeUrl(url);
    if (route.animeId.isEmpty)
      throw StateError('AnimeWitcher anime id is missing');
    final records = await _episodeRecords(route.animeId);
    return _animeWitcherEpisodeMetadata(route, records);
  }

  Object? _aniZipArtworkValue(Map<String, dynamic> item) =>
      item['image'] ??
      item['imageUrl'] ??
      item['image_url'] ??
      item['thumbnail'];

  ({Object? artwork, Object? exactTitles}) Function(int)
  _aniZipEpisodeArtworkLookup(Map<String, dynamic> episodes) {
    Map<int, Object?>? byAbsolute;
    Iterator<dynamic>? remaining;

    return (number) {
      if (number <= 0) return (artwork: null, exactTitles: null);
      final direct = _readEpisodeMap(episodes['$number']);
      // A nonempty exact key wins even if it has no usable artwork.
      if (direct.isNotEmpty) {
        // Snapshot both fields at the same point as the old shallow row
        // copy, before the caller samples its live artwork setting.
        return (
          artwork: _aniZipArtworkValue(direct),
          exactTitles: direct['title'],
        );
      }

      // All-hit payloads never allocate the index or scan absolute numbers.
      // Resume a scan only as far as a miss needs, keeping the first entry
      // for each number (including a first entry with no image).
      if (byAbsolute == null) {
        byAbsolute = <int, Object?>{};
        remaining = episodes.values.iterator;
      }
      final index = byAbsolute!;
      if (index.containsKey(number)) {
        return (artwork: index[number], exactTitles: null);
      }
      final entries = remaining;
      if (entries == null) return (artwork: null, exactTitles: null);
      while (entries.moveNext()) {
        final item = _map(entries.current);
        final absolute = _positiveInt(
          item['absoluteEpisodeNumber'] ?? item['absolute_episode_number'],
        );
        if (absolute <= 0 || index.containsKey(absolute)) continue;
        final image = index[absolute] = _aniZipArtworkValue(item);
        if (absolute == number) return (artwork: image, exactTitles: null);
      }
      remaining = null;
      return (artwork: null, exactTitles: null);
    };
  }

  List<Episode> _animeWitcherEpisodeMetadata(
    _AnimeRoute route,
    List<_EpisodeRecord> records,
  ) {
    String? prefix;
    return records
        .map(
          (record) => Episode(
            name: record.title,
            url:
                '${prefix ??= _episodeUrlPrefix(route.animeId)}${safeEncodeUriComponent(record.id)}',
            season: 1,
            episode: record.number,
            posterUrl: record.image.isEmpty ? null : record.image,
            isFiller: record.isFiller,
            isFinal: record.isFinal,
            serverName: record.serverName,
            serverNumber: record.serverNumber,
            dubStatus: record.dubStatus,
          ),
        )
        .toList(growable: false);
  }

  Future<Map<String, dynamic>?> _readAniZipEpisodeMapping(int malId) async {
    // Details and Player can request the same large source mapping together.
    // Share only its pending bytes/decoded data. Keep each consumer's native
    // episode matching and live feature setting independent and do not cache
    // completed results or failures.
    final pending = _aniZipEpisodeMappingRequests[malId];
    if (pending != null) return pending;
    final request = _getJson(
      _aniZipUrl + '?mal_id=' + Uri.encodeQueryComponent('$malId'),
      timeout: _aniZipTimeout,
    );
    _aniZipEpisodeMappingRequests[malId] = request;
    try {
      return await request;
    } finally {
      if (identical(_aniZipEpisodeMappingRequests[malId], request)) {
        _aniZipEpisodeMappingRequests.remove(malId);
      }
    }
  }

  @override
  Future<List<Episode>> getEpisodeMetadata(String url) async {
    try {
      final route = _parseAnimeUrl(url);
      if (route.animeId.isEmpty) return const <Episode>[];
      final source = await _detailSource(url);
      final resolvedRecords = await _episodeRecords(route.animeId);
      if (resolvedRecords.isEmpty) return const <Episode>[];

      if (!_useAniZipEpisodeImages) {
        return _animeWitcherEpisodeMetadata(route, resolvedRecords);
      }

      final malId = _malId(source);
      if (malId <= 0) {
        return _animeWitcherEpisodeMetadata(route, resolvedRecords);
      }

      final payload = await _readAniZipEpisodeMapping(malId);
      if (payload == null) {
        return _animeWitcherEpisodeMetadata(route, resolvedRecords);
      }
      final episodes = _map(payload['episodes']);
      if (episodes.isEmpty) {
        return _animeWitcherEpisodeMetadata(route, resolvedRecords);
      }
      // Old lookup fallbacks still help artwork, but must not give a different
      // anime's English episode heading to this current work.
      final declaredMalId = _map(payload['mappings'])['mal_id'];
      final hasVerifiedTitleWork =
          _verifiedNativeCatalogueIdsBySource[source]?.malId == malId &&
          (declaredMalId == null ||
              int.tryParse(_text(declaredMalId).trim()) == malId);
      final artworkFor = _aniZipEpisodeArtworkLookup(episodes);
      final output = <Episode>[];
      String? prefix;
      AniZipEnglishEpisodeTitles? titles;
      Set<int>? duplicates;
      for (final record in resolvedRecords) {
        final match = artworkFor(record.number);
        final image = _text(match.artwork);
        final useArtwork = _useAniZipEpisodeImages && image.isNotEmpty;
        String? englishTitle;
        if (hasVerifiedTitleWork &&
            useArtwork &&
            match.artwork is String &&
            AniZipEnglishEpisodeTitles.containsEnglishTitleMap(
              match.exactTitles,
            )) {
          // A missing/fractional number derived from a document id or a
          // truncated season special is not proof of title correspondence.
          if (aniZipMatchesSourceEpisodeNumber(
                record.serverNumber,
                record.number,
              ) &&
              !(duplicates ??= duplicateAniZipSourceEpisodeNumbers(
                resolvedRecords.map((record) => record.number),
              )).contains(record.number)) {
            englishTitle = (titles ??= AniZipEnglishEpisodeTitles(
              episodes,
            )).forEpisode(record.number, sourceSeason: 1);
          }
        }
        output.add(
          Episode(
            name: record.title,
            url:
                '${prefix ??= _episodeUrlPrefix(route.animeId)}${safeEncodeUriComponent(record.id)}',
            season: 1,
            episode: record.number,
            posterUrl: useArtwork
                ? image
                : (record.image.isEmpty ? null : record.image),
            aniZipEnglishTitle: englishTitle,
            isFiller: record.isFiller,
            isFinal: record.isFinal,
            serverName: record.serverName,
            serverNumber: record.serverNumber,
            dubStatus: record.dubStatus,
          ),
        );
      }
      return output;
    } catch (_) {
      return const <Episode>[];
    }
  }

  _EpisodeRoute _parseEpisodeUrl(String data) {
    final parts = data.split('|');
    if (parts.length < 2) return const _EpisodeRoute('', '');
    String animeId = parts.first;
    String episodeId = parts.sublist(1).join('|');
    try {
      animeId = safeDecodeUriComponent(animeId);
    } catch (_) {}
    try {
      episodeId = safeDecodeUriComponent(episodeId);
    } catch (_) {}
    return _EpisodeRoute(animeId.trim(), episodeId.trim());
  }

  /// Read only the selected episode, never a MAL/episode-number match: the
  /// dubbed and subbed edits can have the same number but distinct documents.
  Future<AnimeWitcherEpisodeIntro?> getEpisodeIntro(String episodeUrl) async {
    final route = _parseEpisodeUrl(episodeUrl);
    bool validId(String id) =>
        id.isNotEmpty && !id.contains('/') && id != '.' && id != '..';
    if (!validId(route.animeId) || !validId(route.episodeId)) return null;

    // getEpisodes normally fetched this exact document already. Share an
    // in-flight catalog load too; a summary fallback is not an episode doc.
    final fresh =
        _episodeRecordExpiresAt[route.animeId]?.isAfter(DateTime.now()) == true;
    var records = fresh ? _episodeRecordCache[route.animeId] : null;
    final pending = _episodeRecordRequests[route.animeId];
    if (records == null && pending != null) {
      try {
        records = await pending;
      } catch (_) {
        // The episode may still be individually readable.
      }
    }
    for (final record in records ?? const <_EpisodeRecord>[]) {
      if (record.id == route.episodeId && record.hasIntroDocument) {
        return record.intro; // A real document without an intro is an answer.
      }
    }

    final path = 'anime_list/${route.animeId}/episodes/${route.episodeId}';
    final payload = await _getJson(
      _firestoreUrl(path),
      timeout: _serverTimeout,
    );
    return readAnimeWitcherIntro(_map(payload?['fields'])['intro']);
  }

  _ServerRecord _serverRecord(dynamic raw) {
    final source = _map(raw);
    return _ServerRecord(
      name: _text(source['name']),
      link: _text(source['link']),
      quality: _text(source['quality']),
      originalLink: _text(source['original_link'] ?? source['originalLink']),
      openBrowser:
          source['open_browser'] == true || source['openBrowser'] == true,
      directLink: source['direct_link'] == true || source['directLink'] == true,
      visible: source['visible'] == null ? true : source['visible'] == true,
    );
  }

  String _serverFamily(dynamic raw) {
    final value = raw is _ServerRecord ? raw.name : _text(raw);
    final name = value.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
    if (name == 'GF' || name == 'GOFILE' || name == 'GO FILE') return 'GF';
    if (name == 'PD' || name == 'PIXELDRAIN' || name == 'PIXEL DRAIN')
      return 'PD';
    if (name == 'ST' || name == 'STREAMTAPE' || name == 'STREAM TAPE')
      return 'ST';
    if (name == 'MF' ||
        name == 'MF2' ||
        name == 'MD' ||
        name == 'MEDIAFIRE' ||
        name == 'MEDIA FIRE' ||
        name == 'MEDIAFIRE 2' ||
        name == 'MEDIA FIRE 2') {
      return 'MF';
    }
    return '';
  }

  String _sourceQuality(String value) {
    final raw = value.trim();
    final text = raw.toLowerCase();
    if (text.contains('1080') || text.contains('fhd')) return '1080';
    if (text.contains('720') ||
        RegExp(r'(^|[^a-z])hd([^a-z]|$)').hasMatch(text)) {
      return '720';
    }
    if (text.contains('480') ||
        RegExp(r'(^|[^a-z])sd([^a-z]|$)').hasMatch(text)) {
      return '480';
    }
    if (raw.contains('متعدد') ||
        text.contains('multi') ||
        text.contains('auto')) {
      return 'متعدد';
    }
    final number = RegExp(r'\d{3,4}').firstMatch(raw)?.group(0);
    if (number != null && number.isNotEmpty) return number;
    return raw.isEmpty ? 'متعدد' : raw.replaceFirst(RegExp(r'[pP]$'), '');
  }

  Future<List<_ServerRecord>?> _serverSummary(
    String animeId,
    String episodeId,
  ) async {
    final path = 'anime_list/$animeId/episodes/$episodeId/servers2/all_servers';
    final fields = await _firestoreDocumentFields(
      path,
      timeout: _serverTimeout,
    );
    if (fields.isEmpty) return null;
    if (fields['servers'] is! List) return null;
    return _list(fields['servers'])
        .map<_ServerRecord>(_serverRecord)
        .where(
          (server) =>
              server.visible &&
              server.name.isNotEmpty &&
              server.link.isNotEmpty,
        )
        .toList(growable: false);
  }

  Future<List<_ServerRecord>> _serverCollection(
    String animeId,
    String episodeId,
  ) async {
    final parent = 'anime_list/$animeId/episodes/$episodeId';
    // This is the final lookup, not an optional summary: an outage must
    // release the prefetch entry so the viewer's Retry can fetch again.
    final raw = await _firestoreRestRunQueryOrThrow(
      <String, dynamic>{
        'from': const <Map<String, dynamic>>[
          <String, dynamic>{'collectionId': 'servers'},
        ],
        'where': <String, dynamic>{
          'compositeFilter': <String, dynamic>{
            'op': 'AND',
            'filters': <Map<String, dynamic>>[
              <String, dynamic>{
                'fieldFilter': <String, dynamic>{
                  'field': const <String, dynamic>{'fieldPath': 'name'},
                  'op': 'NOT_EQUAL',
                  'value': const <String, dynamic>{'stringValue': ''},
                },
              },
              <String, dynamic>{
                'fieldFilter': <String, dynamic>{
                  'field': const <String, dynamic>{'fieldPath': 'visible'},
                  'op': 'EQUAL',
                  'value': const <String, dynamic>{'booleanValue': true},
                },
              },
            ],
          },
        },
        'limit': 20,
      },
      parent: parent,
      timeout: _serverTimeout,
    );
    final output = <_ServerRecord>[];
    for (final rowRaw in raw) {
      final document = _map(_map(rowRaw)['document']);
      final server = _serverRecord(_firestoreFields(document['fields']));
      if (server.visible && server.name.isNotEmpty && server.link.isNotEmpty) {
        output.add(server);
      }
    }
    return output;
  }

  Future<List<_ServerRecord>> _fetchServers(
    String animeId,
    String episodeId,
  ) async {
    await _refreshRemoteConstants();
    List<_ServerRecord> servers;
    if (_serverLoadType == 'summary') {
      final summary = await _serverSummary(animeId, episodeId);
      servers = summary ?? await _serverCollection(animeId, episodeId);
    } else {
      servers = await _serverCollection(animeId, episodeId);
    }
    final seen = <String>{};
    return servers
        .where((server) {
          final key =
              '${server.name.toUpperCase()}|${server.quality}|${server.link}';
          return seen.add(key);
        })
        .toList(growable: false);
  }

  String _pixelDrainId(String url) {
    final first = RegExp(
      r'pixeldrain\.(?:com|net)/(?:u|api/file)/([A-Za-z0-9_-]+)',
      caseSensitive: false,
    ).firstMatch(url);
    if (first != null) return first.group(1)!;
    final second = RegExp(
      r'pd\.1drv\.eu\.org/([A-Za-z0-9_-]+)',
      caseSensitive: false,
    ).firstMatch(url);
    return second?.group(1) ?? '';
  }

  bool _isMediaFireSharePage(String value) {
    return RegExp(
      r'^https?://(?:www\.)?mediafire\.com/(?:file|file_premium|download)/',
      caseSensitive: false,
    ).hasMatch(value.trim());
  }

  bool _isMediaFireDirectHost(String value) {
    final uri = Uri.tryParse(value.trim());
    final host = uri?.host.toLowerCase() ?? '';
    return RegExp(r'^download[^.]*\.mediafire\.com$').hasMatch(host) ||
        host.endsWith('.mediafireusercontent.com') ||
        host == 'mediafireusercontent.com';
  }

  bool _isDirectMediaUrl(String url) {
    final lower = url.toLowerCase();
    if (RegExp(
          r'(?:streamtape|strtape|streamadblockplus)\.',
          caseSensitive: false,
        ).hasMatch(lower) ||
        _isMediaFireSharePage(lower) ||
        RegExp(
          r'pixeldrain\.(?:com|net)/u/',
          caseSensitive: false,
        ).hasMatch(lower)) {
      return false;
    }
    return RegExp(
          r'\.(?:m3u8|mp4|mkv|webm|m4v|mov|ts|avi)(?:$|[?#])',
          caseSensitive: false,
        ).hasMatch(url) ||
        lower.contains('/api/file/');
  }

  String _absoluteUrl(String raw, String base) {
    final value = prepareExtractedMediaUrl(raw);
    if (value.isEmpty) return '';
    if (value.startsWith('//')) return 'https:$value';
    final uri = Uri.tryParse(value);
    if (uri != null && uri.hasScheme) return uri.toString();
    final baseUri = Uri.tryParse(base);
    if (baseUri == null) return value;
    try {
      return baseUri.resolve(value).toString();
    } catch (_) {
      return value;
    }
  }

  String _decodeFlexibleBase64(String raw) {
    var value = _text(raw)
        .replaceFirst(RegExp(r'^data:[^,]*;base64,', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    if (value.isEmpty) return '';
    while (value.length % 4 != 0) value += '=';
    try {
      return utf8.decode(base64.decode(value), allowMalformed: true).trim();
    } catch (_) {
      return '';
    }
  }

  String _mediaFireCandidate(String raw, String pageUrl) {
    final candidate = _absoluteUrl(raw, pageUrl);
    if (candidate.isEmpty || _isMediaFireSharePage(candidate)) return '';
    if (_isMediaFireDirectHost(candidate) ||
        RegExp(
          r'\.(?:mp4|mkv|webm|m4v|mov|avi|ts)(?:$|[?#])',
          caseSensitive: false,
        ).hasMatch(candidate)) {
      return candidate;
    }
    return '';
  }

  String _responseCookieHeader(Headers headers) {
    final cookies = <String>[];
    for (final entry in headers.map.entries) {
      if (entry.key.toLowerCase() != 'set-cookie') continue;
      for (final value in entry.value) {
        final cookie = value.split(';').first.trim();
        if (cookie.isNotEmpty && cookie.contains('=')) cookies.add(cookie);
      }
    }
    return cookies.join('; ');
  }

  List<StreamResult> _mediaFireStreams(
    _ServerRecord server,
    String rawUrl, {
    required String baseUrl,
    required String referrer,
    Headers? responseHeaders,
  }) {
    final playable = _mediaFireCandidate(rawUrl, baseUrl);
    if (playable.isEmpty) return const <StreamResult>[];
    final headers = <String, String>{
      'User-Agent': _userAgent,
      'Referer': referrer,
      'Origin': 'https://www.mediafire.com',
      'Accept': '*/*',
      'Accept-Encoding': 'identity',
    };
    if (responseHeaders != null) {
      final cookie = _responseCookieHeader(responseHeaders);
      if (cookie.isNotEmpty) headers['Cookie'] = cookie;
    }
    return <StreamResult>[_serverStream(server, playable, headers: headers)];
  }

  Future<List<StreamResult>> _extractMediaFire(_ServerRecord server) async {
    // Keep AnimeWitcher's MF2 `/file_premium/` route intact. Rewriting it to
    // `/file/` requests a different page and can yield a successful HTML
    // response instead of the premium download URL expected by the player.
    final pageUrl = mediaFirePageRequestUrl(server.link);
    if (pageUrl.isEmpty) return const <StreamResult>[];
    final response = await _getText(
      pageUrl,
      timeout: _mediaFireTimeout,
      headers: const <String, String>{
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Referer': 'https://www.mediafire.com/',
        'Origin': 'https://www.mediafire.com',
        'Accept-Language': 'en-US,en;q=0.9',
        'Cache-Control': 'no-cache',
      },
    );
    if (response == null) return const <StreamResult>[];
    final finalUrl = response.realUri.toString();
    var playable = _mediaFireCandidate(finalUrl, pageUrl);
    final body = normalizePageEscapes(response.data ?? '');
    if (playable.isEmpty) {
      final anchorPattern = RegExp(r'<a\b[^>]*>', caseSensitive: false);
      for (final match in anchorPattern.allMatches(body)) {
        final tag = match.group(0) ?? '';
        if (!RegExp(
          r'''\bid\s*=\s*["']downloadButton["']|\baria-label\s*=\s*["']Download file["']|\bclass\s*=\s*["'][^"']*\bpopsok\b''',
          caseSensitive: false,
        ).hasMatch(tag)) {
          continue;
        }
        final href = RegExp(
          r'''\bhref\s*=\s*(?:["']([^"']+)["']|([^\s>]+))''',
          caseSensitive: false,
        ).firstMatch(tag);
        playable = _mediaFireCandidate(
          href?.group(1) ?? href?.group(2) ?? '',
          finalUrl,
        );
        if (playable.isNotEmpty) break;
      }
    }
    if (playable.isEmpty) {
      final scrambled = RegExp(
        r'''data-scrambled-url\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      );
      for (final match in scrambled.allMatches(body)) {
        final decoded = _decodeFlexibleBase64(match.group(1) ?? '');
        playable = _mediaFireCandidate(decoded, finalUrl);
        if (playable.isNotEmpty) break;
      }
    }
    if (playable.isEmpty) {
      for (final pattern in <RegExp>[
        RegExp(
          r'''https?://download[^/\s"'<>\\]+\.mediafire\.com/[^\s"'<>\\]+''',
          caseSensitive: false,
        ),
        RegExp(
          r'''https?://[^/\s"'<>\\]+\.mediafireusercontent\.com/[^\s"'<>\\]+''',
          caseSensitive: false,
        ),
      ]) {
        final match = pattern.firstMatch(body);
        if (match != null) {
          playable = _mediaFireCandidate(match.group(0) ?? '', finalUrl);
          if (playable.isNotEmpty) break;
        }
      }
    }
    if (playable.isEmpty) return const <StreamResult>[];
    final shareReferrer = _isMediaFireSharePage(finalUrl) ? finalUrl : pageUrl;
    return _mediaFireStreams(
      server,
      playable,
      baseUrl: finalUrl.isEmpty ? pageUrl : finalUrl,
      referrer: shareReferrer,
      responseHeaders: response.headers,
    );
  }

  bool _streamTapeNoiseMatches(String value, String canonical) {
    return value.toLowerCase().replaceAll('g', '') ==
        canonical.toLowerCase().replaceAll('g', '');
  }

  String _canonicalStreamTapeUrl(String raw) {
    var value = prepareExtractedMediaUrl(raw);
    if (value.startsWith('//')) value = 'https:$value';
    if (value.startsWith('/')) value = 'https://streamtape.com$value';
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme) return '';
    var host = uri.host.toLowerCase();
    var endpoint = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
    if (_streamTapeNoiseMatches(host, 'streamtape.com'))
      host = 'streamtape.com';
    if (_streamTapeNoiseMatches(endpoint, 'get_video')) endpoint = 'get_video';
    final params = <String>[];
    var hasId = false;
    uri.query.split('&').where((part) => part.isNotEmpty).forEach((part) {
      final index = part.indexOf('=');
      var key = index >= 0 ? part.substring(0, index) : part;
      final rest = index >= 0 ? part.substring(index + 1) : '';
      for (final canonical in const <String>['id', 'expires', 'ip', 'token']) {
        if (_streamTapeNoiseMatches(key, canonical)) {
          key = canonical;
          break;
        }
      }
      if (key.toLowerCase() == 'id' && rest.isNotEmpty) hasId = true;
      params.add(index >= 0 ? '$key=$rest' : key);
    });
    if (host != 'streamtape.com' || endpoint != 'get_video' || !hasId)
      return '';
    return '${uri.scheme.toLowerCase()}://$host/$endpoint?${params.join('&')}';
  }

  String _streamTapeConstructedUrl(String body) {
    final source = normalizePageEscapes(body);
    final constructed = RegExp(
      r'''innerHTML\s*=\s*["']([^"']+)["']\s*\+\s*\(\s*["']([^"']+)["']\s*\)''',
      caseSensitive: false,
    ).firstMatch(source);
    if (constructed != null) {
      final first = constructed.group(1) ?? '';
      final rawSecond = constructed.group(2) ?? '';
      final second = rawSecond.length > 3 ? rawSecond.substring(3) : rawSecond;
      final value = _canonicalStreamTapeUrl(first + second);
      if (value.isNotEmpty) return value;
    }
    for (final pattern in <RegExp>[
      RegExp(r'''id=["']ideoooolink["'][^>]*>([^<]+)<''', caseSensitive: false),
      RegExp(r'''id=["']robotlink["'][^>]*>([^<]+)<''', caseSensitive: false),
      RegExp(r'''id=["']norobotlink["'][^>]*>([^<]+)<''', caseSensitive: false),
      RegExp(r'''id=["']videolink["'][^>]*>([^<]+)<''', caseSensitive: false),
      RegExp(
        r'''(?:innerHTML|src)\s*=\s*["'](//[^"']*get[^"']*video[^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''["'](https?://[^"']*get[^"']*video\?[^"']+)["']''',
        caseSensitive: false,
      ),
    ]) {
      final match = pattern.firstMatch(source);
      if (match == null) continue;
      final value = _canonicalStreamTapeUrl(match.group(1) ?? '');
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  Future<List<StreamResult>> _extractStreamTape(_ServerRecord server) async {
    final response = await _getText(
      server.link,
      timeout: _streamTimeout,
      headers: const <String, String>{
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Referer': 'https://streamtape.com/',
        'Origin': 'https://streamtape.com',
      },
    );
    if (response == null) return const <StreamResult>[];
    final tokenUrl = _streamTapeConstructedUrl(response.data ?? '');
    if (tokenUrl.isEmpty) return const <StreamResult>[];
    final playbackUrl = '$tokenUrl${tokenUrl.contains('?') ? '&' : '?'}dl=1';
    return <StreamResult>[
      _serverStream(
        server,
        playbackUrl,
        headers: <String, String>{
          'User-Agent': _userAgent,
          'Referer': response.realUri.toString(),
          'Origin': 'https://streamtape.com',
          'Accept-Encoding': 'identity',
        },
      ),
    ];
  }

  static const String _sourceTokenPrefix = 'animewitcher-source://';

  String _encodeServerSource(_ServerRecord server) {
    final payload = jsonEncode(<String, dynamic>{
      'name': server.name,
      'link': server.link,
      'quality': server.quality,
      'original_link': server.originalLink,
      'open_browser': server.openBrowser,
      'direct_link': server.directLink,
      'visible': server.visible,
    });
    final encoded = base64Url.encode(utf8.encode(payload)).replaceAll('=', '');
    return '$_sourceTokenPrefix$encoded';
  }

  _ServerRecord? _decodeServerSource(String value) {
    if (!value.startsWith(_sourceTokenPrefix)) return null;
    var encoded = value.substring(_sourceTokenPrefix.length);
    while (encoded.length % 4 != 0) encoded += '=';
    try {
      final decoded = utf8.decode(base64Url.decode(encoded));
      final payload = jsonDecode(decoded);
      if (payload is! Map) return null;
      return _serverRecord(Map<String, dynamic>.from(payload));
    } catch (_) {
      return null;
    }
  }

  Future<_ServerWords?> _serverWords(String serverName) async {
    final cleanName = serverName.trim();
    if (cleanName.isEmpty) return null;
    final fields = await _firestoreDocumentFields(
      'Settings/servers/servers/$cleanName',
      timeout: _serverTimeout,
    );
    if (fields.isEmpty) return null;
    final word1 = _text(fields['word1']);
    final word2 = _text(fields['word2']);
    if (word1.isEmpty || word2.isEmpty) return null;
    return _ServerWords(
      name: _text(fields['name']).isEmpty ? cleanName : _text(fields['name']),
      word1: word1,
      word2: word2,
      word3: _text(fields['word3']),
      word4: _text(fields['word4']),
    );
  }

  StreamResult _serverStream(
    _ServerRecord server,
    String url, {
    Map<String, String>? headers,
  }) {
    return StreamResult(
      url: url,
      source: server.name,
      quality: _sourceQuality(server.quality),
      headers: headers,
      refreshUrl: _encodeServerSource(server),
    );
  }

  Future<List<StreamResult>> _extractUsingAnimeWitcherWords(
    _ServerRecord server,
  ) async {
    final words = await _serverWords(server.name);
    if (words == null) return const <StreamResult>[];
    final response = await _getText(server.link, timeout: _streamTimeout);
    if (response == null) return const <StreamResult>[];
    final body = response.data ?? '';
    final rawName = server.name.trim().toUpperCase();

    try {
      if (rawName == 'MF') {
        final first = extractBetweenWords(
          body,
          words.word1,
          words.word2,
        ).trim();
        if (first.isEmpty) return const <StreamResult>[];
        var next = first;
        if (next.endsWith('/') || next.endsWith('"') || next.endsWith("'")) {
          next = next.substring(0, next.length - 1);
        }
        if (!next.startsWith('http://') && !next.startsWith('https://')) {
          next = 'https://$next';
        }
        final secondResponse = await _getText(next, timeout: _mediaFireTimeout);
        if (secondResponse == null ||
            words.word3.isEmpty ||
            words.word4.isEmpty) {
          return const <StreamResult>[];
        }
        final finalUrl = prepareExtractedMediaUrl(
          extractBetweenWords(
            secondResponse.data ?? '',
            words.word3,
            words.word4,
          ),
        );
        if (finalUrl.isEmpty) return const <StreamResult>[];
        final mediaFire = _mediaFireStreams(
          server,
          finalUrl,
          baseUrl: secondResponse.realUri.toString(),
          referrer: secondResponse.realUri.toString(),
          responseHeaders: secondResponse.headers,
        );
        if (mediaFire.isNotEmpty) return mediaFire;
        return const <StreamResult>[];
      }

      var finalUrl = rawName == 'GF'
          ? extractGenericServer(body, words.word1, words.word2)
          : prepareExtractedMediaUrl(
              extractBetweenWords(body, words.word1, words.word2),
            );
      // GF pages sometimes serialize the same payload as a plain word slice
      // instead of the generic marker-in-slice form. Try the other cut before
      // giving up, otherwise playback dies silently on a markup tweak.
      if (finalUrl.isEmpty && rawName == 'GF') {
        finalUrl = prepareExtractedMediaUrl(
          extractBetweenWords(body, words.word1, words.word2),
        );
      }
      if (finalUrl.isEmpty) return const <StreamResult>[];

      if (rawName == 'ST') {
        final equals = finalUrl.indexOf('=');
        if (equals >= 0 && equals + 1 < finalUrl.length) {
          finalUrl = finalUrl.substring(equals + 1).trim();
        }
        if (finalUrl.contains('+')) return const <StreamResult>[];
        if (words.name.trim().toUpperCase() == 'ST' &&
            !finalUrl.startsWith('http://') &&
            !finalUrl.startsWith('https://')) {
          finalUrl =
              'https://streamtape.com/get_video?id=${Uri.encodeQueryComponent(finalUrl)}&dl=1';
        }
      } else if (rawName == 'KF' &&
          !finalUrl.startsWith('http://') &&
          !finalUrl.startsWith('https://')) {
        finalUrl = 'https://$finalUrl';
      }

      if (finalUrl.isEmpty) return const <StreamResult>[];
      finalUrl = prepareExtractedMediaUrl(finalUrl);
      if (finalUrl.isEmpty || !looksLikeStreamUrl(finalUrl)) {
        return const <StreamResult>[];
      }

      if (_serverFamily(server) == 'MF') {
        final absolute = _absoluteUrl(finalUrl, response.realUri.toString());
        final direct = _mediaFireStreams(
          server,
          absolute,
          baseUrl: response.realUri.toString(),
          referrer: response.realUri.toString(),
          responseHeaders: response.headers,
        );
        if (direct.isNotEmpty) return direct;
        if (_isMediaFireSharePage(absolute)) {
          return _extractMediaFire(
            _ServerRecord(
              name: server.name,
              link: absolute,
              quality: server.quality,
              originalLink: server.originalLink,
              openBrowser: server.openBrowser,
              directLink: false,
              visible: server.visible,
            ),
          );
        }
        return const <StreamResult>[];
      }

      // Legacy GF wrappers may expose a GoFile share instead of a media URL.
      if (rawName == 'GF') {
        if (_isGoFileUrl(finalUrl)) return _resolveGoFile(server, finalUrl);
        return <StreamResult>[_serverStream(server, finalUrl)];
      }

      return <StreamResult>[
        _serverStream(
          server,
          finalUrl,
          headers: <String, String>{
            'User-Agent': _userAgent,
            'Referer': response.realUri.toString(),
          },
        ),
      ];
    } catch (_) {
      return const <StreamResult>[];
    }
  }

  bool _isGoFileUrl(String link) {
    final uri = Uri.tryParse(link);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return false;
    }
    return uri.host == 'gofile.io' || uri.host.endsWith('.gofile.io');
  }

  Future<List<StreamResult>> _resolveGoFile(
    _ServerRecord server,
    String link,
  ) async {
    final streams = await _goFileResolver.resolveHostedLink(
      link,
      link,
      WitanimeSourceToken(
        kind: 'download',
        watchUrl: link,
        token: link,
        label: 'GoFile',
        tier: server.quality,
      ),
    );
    return [
      for (final stream in streams)
        _serverStream(server, stream.url, headers: stream.headers),
    ];
  }

  Future<List<StreamResult>> _resolveServer(_ServerRecord server) async {
    final family = _serverFamily(server);
    // A GoFile share can end in .mp4 or be marked direct in Firestore.
    if (family == 'GF') {
      for (final raw in [server.link, server.originalLink]) {
        final link = prepareExtractedMediaUrl(raw);
        if (_isGoFileUrl(link)) return _resolveGoFile(server, link);
      }
    }
    if (server.directLink || _isDirectMediaUrl(server.link)) {
      return <StreamResult>[
        _serverStream(
          server,
          server.link,
          headers: <String, String>{
            'User-Agent': _userAgent,
            'Referer': server.originalLink.isNotEmpty
                ? server.originalLink
                : server.link,
          },
        ),
      ];
    }

    if (family == 'PD') {
      final id = _pixelDrainId(server.link);
      if (id.isNotEmpty) {
        return <StreamResult>[
          _serverStream(
            server,
            'https://pixeldrain.com/api/file/${Uri.encodeComponent(id)}',
            headers: const <String, String>{
              'User-Agent': _userAgent,
              'Referer': 'https://pixeldrain.com/',
              'Origin': 'https://pixeldrain.com',
            },
          ),
        ];
      }
    }

    if (family == 'ST') {
      final extracted = await _extractStreamTape(server);
      if (extracted.isNotEmpty) return extracted;
    }
    if (family == 'MF') {
      final extracted = await _extractMediaFire(server);
      if (extracted.isNotEmpty) return extracted;
    }

    // AnimeWitcher's Android app resolves non-direct servers using the
    // server-specific word1..word4 document from Settings/servers/servers.
    return _extractUsingAnimeWitcherWords(server);
  }

  @override
  Future<List<StreamResult>> loadStreamSources(String url) async {
    final selected = _decodeServerSource(url);
    if (selected != null) {
      return <StreamResult>[
        StreamResult(
          url: url,
          source: selected.name,
          quality: _sourceQuality(selected.quality),
          requiresResolution: true,
        ),
      ];
    }

    final route = _parseEpisodeUrl(url);
    if (route.animeId.isEmpty || route.episodeId.isEmpty) {
      throw StateError('Invalid AnimeWitcher episode data');
    }
    final servers = await _fetchServers(route.animeId, route.episodeId);
    return servers
        .map(
          (server) => StreamResult(
            url: _encodeServerSource(server),
            source: server.name,
            quality: _sourceQuality(server.quality),
            requiresResolution: true,
          ),
        )
        .toList(growable: false);
  }

  @override
  bool isExplicitStreamSelection(String url) =>
      url.startsWith(_sourceTokenPrefix);

  @override
  Future<List<StreamResult>> loadStreams(String url) async {
    final selected = _decodeServerSource(url);
    if (selected != null) {
      return _resolveServer(selected);
    }

    final route = _parseEpisodeUrl(url);
    if (route.animeId.isEmpty || route.episodeId.isEmpty) {
      throw StateError('Invalid AnimeWitcher episode data');
    }
    final servers = await _fetchServers(route.animeId, route.episodeId);
    if (servers.isEmpty) return const <StreamResult>[];

    // No preferred server: legacy callers receive every server that resolves.
    final groups = await Future.wait(servers.map((server) async {
      if (_serverFamily(server) != 'GF') return _resolveServer(server);
      try {
        return await _resolveServer(server);
      } catch (_) {
        // A failed GoFile session must not hide other playable servers.
        return const <StreamResult>[];
      }
    }));
    final seen = <String>{};
    final output = <StreamResult>[];
    for (final group in groups) {
      for (final stream in group) {
        if (stream.url.isEmpty || !seen.add(stream.url)) continue;
        output.add(stream);
      }
    }
    return output;
  }
}

/// A joined raw public batch can serve multiple callers. Decode lazily only
/// after a caller's other batches succeed, retaining exact original error
/// ordering. The decoded hits are private, read-only inputs to each caller's
/// independent model/seed/filter projection, never a completed cache.
class _AnimeListMalIdBatch {
  _AnimeListMalIdBatch(List<dynamic> rows) : _rows = rows;

  List<dynamic>? _rows;
  Map<String, Map<String, dynamic>>? _hits;

  Map<String, Map<String, dynamic>> hits(AnimeWitcherNativeProvider provider) {
    final cached = _hits;
    if (cached != null) return cached;
    final decoded = provider._projectAnimeListMalIdBatch(_rows!);
    _hits = decoded;
    _rows = null;
    return decoded;
  }
}

class _AnimeRoute {
  const _AnimeRoute({required this.animeId, required this.hit});
  final String animeId;
  final Map<String, dynamic> hit;
}

class _EpisodeRoute {
  const _EpisodeRoute(this.animeId, this.episodeId);
  final String animeId;
  final String episodeId;
}

class _EpisodeRecord {
  const _EpisodeRecord({
    required this.hasIntroDocument,
    this.intro,
    required this.id,
    required this.number,
    this.serverNumber,
    required this.sortOrder,
    required this.title,
    required this.serverName,
    required this.image,
    required this.isFiller,
    this.isFinal = false,
    this.dubStatus = DubStatus.none,
  });
  final bool hasIntroDocument;
  final AnimeWitcherEpisodeIntro? intro;
  final String id;
  final int number;
  final String? serverNumber;
  final int sortOrder;
  final String title;
  final String serverName;
  final String image;
  final bool isFiller;
  final bool isFinal;
  final DubStatus dubStatus;
}

class _MangaCatalog {
  _MangaCatalog(this.at, this._hits);

  final DateTime at;
  final List<Map<String, Object?>> _hits;
  ({_MangaCatalogFilter filter, List<Map<String, Object?>> hits})? _prepared;

  List<Map<String, Object?>> matching(ProviderSearchFilters filters) {
    final filter = _MangaCatalogFilter(filters);
    final previous = _prepared;
    if (previous != null && previous.filter.sameAs(filter)) {
      return previous.hits;
    }
    // Scope the bounded memo to this one catalogue projection. The prepared
    // view and raw catalog never retain the derived label lists.
    final genreMemo = filter._genres.isEmpty ? null : <String, List<String>>{};
    // A prepared view never retains this raw facet normalization memo.
    final facetMemo = filter._statuses.isNotEmpty ||
            filter._types.isNotEmpty ||
            filter._years.isNotEmpty
        ? <String, String>{}
        : null;
    final hits = AnimeWitcherNativeProvider._sortMangaHits(
      _hits
          .where((hit) => filter.matches(
                hit, genreMemo: genreMemo, facetMemo: facetMemo,
              ))
          .toList(growable: false),
      filter.sort,
      reuseUnsortedInput: true,
    );
    // Keep just the last view with its raw catalog, never a cache per filter.
    _prepared = (filter: filter, hits: hits);
    return hits;
  }
}

class _MangaCatalogFilter {
  _MangaCatalogFilter(ProviderSearchFilters filters)
    : sort = filters.sort,
      _statuses = filters.statuses.map(_looseArabic).toSet(),
      _types = filters.types.map(_looseArabic).toSet(),
      _years = filters.years.map(_looseArabic).toSet(),
      _genres = filters.genres.map(_genreKey).toSet();

  final String sort;
  final Set<String> _statuses;
  final Set<String> _types;
  final Set<String> _years;
  final Set<String> _genres;
  late final String? _singleGenre = _genres.length == 1 ? _genres.single : null;

  // Spelling in the catalog is not consistent (e.g. ى for ي).
  static String _looseArabic(String value) => value
      .trim()
      .replaceAll('ى', 'ي')
      .replaceAll('أ', 'ا')
      .replaceAll('إ', 'ا');

  static final _joinedGenres = RegExp(r'[,،|/]');
  static String _genreKey(String value) => _looseArabic(value).toLowerCase();

  static const _maxGenreMemoEntries = 128;
  static const _maxGenreMemoLabelLength = 256;
  static int _debugGenreNormalizations = 0;

  static Iterable<String> _normalizedGenreLabel(String label) sync* {
    assert(() {
      _debugGenreNormalizations++;
      return true;
    }());
    if (_joinedGenres.hasMatch(label)) {
      for (final part in mangaGenreLabels([label])) {
        yield _genreKey(part);
      }
    } else {
      yield _genreKey(label);
    }
  }

  static Iterable<String> _genreKeys(
    Object? raw,
    Map<String, List<String>>? memo,
  ) sync* {
    final labels = switch (raw) {
      List<Object?> list => list,
      _ => const <Object?>[],
    };
    for (final rawLabel in labels) {
      // Preserve every source conversion, including malformed/non-string
      // values. Only the pure normalization of its resulting text is reused.
      final label = '$rawLabel';
      final cached = memo?[label];
      if (cached != null) {
        yield* cached;
      } else if (memo != null &&
          memo.length < _maxGenreMemoEntries &&
          label.length <= _maxGenreMemoLabelLength) {
        final keys = _normalizedGenreLabel(label).toList(growable: false);
        memo[label] = keys;
        yield* keys;
      } else {
        yield* _normalizedGenreLabel(label);
      }
    }
  }

  bool sameAs(_MangaCatalogFilter other) =>
      sort == other.sort &&
      setEquals(_statuses, other._statuses) &&
      setEquals(_types, other._types) &&
      setEquals(_years, other._years) &&
      setEquals(_genres, other._genres);

  static const _maxFacetMemoEntries = 128;
  static const _maxFacetMemoLabelLength = 256;

  static bool _accepts(
    Set<String> wanted,
    Object? value,
    Map<String, String>? memo,
  ) {
    if (wanted.isEmpty) return true;
    // Preserve every raw conversion and its error/side-effect order. Only
    // the pure normalization of that resulting string is shared.
    final label = '${value ?? ''}';
    final eligible = label.length <= _maxFacetMemoLabelLength ? memo : null;
    final cached = eligible?[label];
    if (cached != null) return wanted.contains(cached);
    final normalized = _looseArabic(label);
    if (eligible != null && eligible.length < _maxFacetMemoEntries) {
      eligible[label] = normalized;
    }
    return wanted.contains(normalized);
  }

  bool matches(
    Map<String, Object?> hit, {
    Map<String, List<String>>? genreMemo,
    Map<String, String>? facetMemo,
  }) {
    final rawDetails = hit['details'];
    final details = switch (rawDetails) {
      Map<String, Object?> value => value,
      Map<Object?, Object?> value => Map<String, Object?>.from(value),
      _ => const <String, Object?>{},
    };
    if (!_accepts(_statuses, details['status'] ?? details['state'], facetMemo) ||
        !_accepts(_types, hit['type'], facetMemo) ||
        !_accepts(_years, details['year'], facetMemo)) {
      return false;
    }
    if (_genres.isEmpty) return true;
    final genreKeys = _genreKeys(hit['tags'], genreMemo);
    final wanted = _singleGenre;
    if (wanted != null) {
      // The common one-genre case does not need a Set.
      var found = false;
      for (final key in genreKeys) {
        if (key == wanted) found = true;
      }
      return found;
    }
    final tags = genreKeys.toSet();
    return _genres.every(tags.contains);
  }
}

class _RelatedCandidate {
  const _RelatedCandidate(this.malId, this.type, this.label);
  final int malId;
  final String type;
  final String label;
}

class _ServerRecord {
  const _ServerRecord({
    required this.name,
    required this.link,
    required this.quality,
    required this.originalLink,
    required this.openBrowser,
    required this.directLink,
    required this.visible,
  });
  final String name;
  final String link;
  final String quality;
  final String originalLink;
  final bool openBrowser;
  final bool directLink;
  final bool visible;
}

class _ServerWords {
  const _ServerWords({
    required this.name,
    required this.word1,
    required this.word2,
    required this.word3,
    required this.word4,
  });
  final String name;
  final String word1;
  final String word2;
  final String word3;
  final String word4;
}

@immutable
class AnimeWitcherHomeSection {
  const AnimeWitcherHomeSection({
    required this.title,
    required this.type,
    this.variant = '',
    required this.indexName,
    required this.searchText,
    required this.hitsPerPage,
    required this.order,
    required this.enabled,
    required this.autoScroll,
  });

  final String title;
  final String type;
  final String variant;
  final String indexName;
  final String searchText;
  final int hitsPerPage;
  final int order;
  final bool enabled;
  final bool autoScroll;

  String get id {
    final index = indexName.trim().toLowerCase();
    if (type == 'carousel') return 'featured';
    if (type == 'continue_watching' || type == 'manga_recent') return type;
    if (type == 'manga' || type == 'most_viewed_manga')
      return 'most_viewed_manga';
    if (type == 'characters' || type == 'popular_characters') {
      return 'popular_characters';
    }
    if (type == 'recent' ||
        type == 'anime_recent' ||
        index == 'recent' ||
        isLatestEpisodesSectionTitle(title))
      return 'recent';
    if (type == 'news' || index.contains('news')) return 'news';
    if (index == 'series_date_created') return 'recently_added';
    if (index == 'most_watched_animations') return 'most_watched_animation';
    if (variant == 'most_viewed' ||
        type == 'most_viewed_anime' ||
        (type == 'anime' && index == 'series' && searchText.isEmpty)) {
      return 'most_viewed_anime';
    }
    return 'catalog:$type:$index:$searchText';
  }

  bool get isMedia => switch (id) {
    'continue_watching' ||
    'manga_recent' ||
    'popular_characters' ||
    'news' => false,
    _ => true,
  };

  String get dataKey => id == 'featured' ? 'Trending' : title;
}

class _HomePlan {
  const _HomePlan({required this.index, this.query = '', this.recent = false});
  final String index;
  final String query;
  final bool recent;
}
