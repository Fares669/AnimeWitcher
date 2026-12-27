part of 'artwork_fallback_service.dart';

/// Keep the backdrop distinct from the title art. In particular, a poster
/// isn't a banner, and neither is an acceptable substitute for a ClearLogo.
typedef AnimeHeroArtwork = ({String? logoUrl, String? bannerUrl});

/// A small, value-equal family key. MultimediaItem's equality intentionally
/// ignores artwork, and passing a full resolved item would retain episodes.
typedef AnimeHeroArtworkRequest = ({
  int? aniListId,
  int? malId,
  String? logoUrl,
  String? bannerUrl,
  bool includeBanner,
});

AnimeHeroArtworkRequest animeHeroArtworkRequest(
  MultimediaItem item, {
  bool includeBanner = false,
}) {
  final ids = _heroItemIds(item);
  final banner = includeBanner ? _heroUrl(item.bannerUrl) : null;
  final posterAsBanner = banner == item.posterUrl.trim() ||
      banner == item.fullPosterUrl?.trim();
  return (
    aniListId: ids.aniListId,
    malId: ids.malId,
    logoUrl: _heroUrl(item.logoUrl),
    bannerUrl: posterAsBanner ? null : banner,
    includeBanner: includeBanner,
  );
}

/// Anime films can be labelled movie by the catalogue. Do not apply the new
/// design to unrelated video sources or to the manga namespace.
bool supportsCinematicAnimeArtwork(MultimediaItem item) {
  if (item.contentType == MultimediaContentType.anime) return true;
  if (!_heroAnimeNamespace(item.contentType)) return false;
  const animeSources = {
    animeWitcherNativeProviderId,
    'animewitcher',
    'anime witcher',
    'anime3rb',
    'witanime',
  };
  if (animeSources.contains(item.provider?.trim().toLowerCase())) return true;
  final ids = _heroItemIds(item);
  return ids.aniListId != null || ids.malId != null;
}

bool _heroAnimeNamespace(MultimediaContentType type) => switch (type) {
  MultimediaContentType.anime ||
  MultimediaContentType.movie ||
  MultimediaContentType.series => true,
  _ => false,
};

_HeroWorkIds _heroItemIds(MultimediaItem item) {
  final verified = item.nativeCatalogueIds;
  if (!_heroAnimeNamespace(item.contentType) ||
      verified?.hasAmbiguousIds == true) {
    return (aniListId: null, malId: null);
  }
  if (verified != null) {
    return (
      aniListId: _heroId(verified.aniListId),
      malId: _heroId(verified.malId),
    );
  }
  // Unresolved home entries carry exact catalogue IDs in syncData. Never
  // guess by title: sequels, movies and remakes often have the same name.
  return (
    aniListId: _heroSyncId(item.syncData, const [
      'aniList_id',
      'anilist_id',
      'aniListId',
      'anilistId',
      'anilist',
    ]),
    malId: _heroSyncId(item.syncData, const ['mal_id', 'malId', 'malID']),
  );
}

final _heroDecimal = RegExp(r'^\d{1,10}$');

int? _heroId(Object? raw) {
  final text = raw is String ? raw.trim() : '';
  final id = raw is int
      ? raw
      : _heroDecimal.hasMatch(text)
      ? int.tryParse(text)
      : null;
  // GraphQL Int, also valid for AniZip's ID parameters.
  return id != null && id > 0 && id <= 2147483647 ? id : null;
}

int? _heroSyncId(Map<String, String>? sync, List<String> aliases) {
  int? result;
  for (final alias in aliases) {
    final raw = sync?[alias]?.trim();
    if (raw == null || raw.isEmpty || raw == '0') continue;
    final id = _heroId(raw);
    if (id == null || (result != null && result != id)) return null;
    result = id;
  }
  return result;
}

String? _heroUrl(Object? raw) {
  if (raw is! String) return null;
  final text = raw.trim();
  final uri = Uri.tryParse(text);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return text;
}

AnimeHeroArtwork _localHeroArtwork(AnimeHeroArtworkRequest request) => (
  logoUrl: request.logoUrl,
  bannerUrl: request.includeBanner ? request.bannerUrl : null,
);

bool _needsHeroLookup(AnimeHeroArtworkRequest request) =>
    (request.aniListId != null || request.malId != null) &&
    (request.logoUrl == null ||
        (request.includeBanner && request.bannerUrl == null));

/// An optional enrichment. The UI can show the existing backdrop and title
/// while loading, and watch only the active hero rather than a rail of tiles.
final animeHeroArtworkProvider = FutureProvider.autoDispose
    .family<AnimeHeroArtwork, AnimeHeroArtworkRequest>((ref, request) {
      if (!_needsHeroLookup(request)) return _localHeroArtwork(request);
      return ref.watch(artworkFallbackServiceProvider).heroArtworkFor(request);
    });

// Survives the Home → Details route change without retaining a screen or a
// completed AniZip response (which can include hundreds of episodes).
final _animeHeroArtworkResolverProvider = Provider<_AnimeHeroArtworkResolver>(
  (ref) => _AnimeHeroArtworkResolver(),
);

typedef _HeroWorkIds = ({int? aniListId, int? malId});
typedef _AniZipArtworkKey = ({String type, int id});
typedef _AniZipArtworkResponse = ({Map<String, dynamic>? data, bool answered});
typedef _HeroSource<T> = ({T? value, bool answered});

/// Keeps recent positive and negative answers bounded. A timeout, rate limit
/// or outage is not evidence that the title has no logo or backdrop.
final class _HeroSourceCache<K, V> {
  _HeroSourceCache({required this.hasArt});

  final bool Function(V) hasArt;
  static const _max = 160;
  static const _hitLife = Duration(hours: 12);
  static const _missLife = Duration(minutes: 20);
  final _answers = <K, ({V? value, DateTime expires})>{};
  final _inFlight = <K, Future<_HeroSource<V>>>{};

  Future<_HeroSource<V>> read(K key, Future<_HeroSource<V>> Function() fetch) {
    final cached = _answers.remove(key);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _answers[key] = cached;
      return Future.value((value: cached.value, answered: true));
    }
    return _inFlight.putIfAbsent(key, () {
      return fetch()
          .then((answer) {
            if (answer.answered) {
              final value = answer.value;
              final hit = value != null && hasArt(value);
              _answers[key] = (
                value: value,
                expires: DateTime.now().add(hit ? _hitLife : _missLife),
              );
              while (_answers.length > _max) {
                _answers.remove(_answers.keys.first);
              }
            }
            return answer;
          })
          .whenComplete(() {
            _inFlight.remove(key);
          });
    });
  }
}

typedef _AniZipHeroArt = ({AnimeHeroArtwork artwork, _HeroWorkIds ids});

final class _AnimeHeroArtworkResolver {
  static const _timeout = Duration(seconds: 6);
  final _aniZip = _HeroSourceCache<_AniZipArtworkKey, _AniZipHeroArt>(
    hasArt: (entry) =>
        entry.artwork.logoUrl != null && entry.artwork.bannerUrl != null,
  );
  final _aniList = _HeroSourceCache<_HeroWorkIds, String>(hasArt: (_) => true);

  Future<AnimeHeroArtwork> resolve(
    ArtworkFallbackService service,
    AnimeHeroArtworkRequest request,
  ) async {
    final ids = (aniListId: request.aniListId, malId: request.malId);
    final needsBanner = request.includeBanner && request.bannerUrl == null;
    // Start the missing assets together. A caller with a known logo and a
    // missing banner tries AniList before spending an AniZip request.
    final logoLookup = request.logoUrl == null ? _zipArt(service, ids) : null;
    final aniListBanner = needsBanner
        ? (await _aniList.read(ids, () => _bannerFromAniList(service, ids))).value
        : null;
    final zipped = logoLookup != null
        ? await logoLookup
        : needsBanner && aniListBanner == null
        ? await _zipArt(service, ids)
        : null;
    return (
      logoUrl: request.logoUrl ?? zipped?.logoUrl,
      bannerUrl: request.includeBanner
          ? request.bannerUrl ?? aniListBanner ?? zipped?.bannerUrl
          : null,
    );
  }

  Future<AnimeHeroArtwork?> _zipArt(
    ArtworkFallbackService service,
    _HeroWorkIds ids,
  ) async {
    // Prefer the MAL alias so existing poster/banner fallback in-flight work
    // can share it. AniList-only entries and MAL mapping misses still work.
    final malId = ids.malId;
    final aniListId = ids.aniListId;
    final aliases = <_AniZipArtworkKey>[
      if (malId != null) (type: 'mal_id', id: malId),
      if (aniListId != null) (type: 'anilist_id', id: aniListId),
    ];
    for (final key in aliases) {
      final result = await _aniZip.read(key, () async {
        final response = await service._aniZipMappings(key).timeout(
          _timeout,
          onTimeout: () => (data: null, answered: false),
        );
        final data = response.data;
        return (
          value: data == null ? null : _parseAniZip(data),
          answered: response.answered,
        );
      });
      // A server outage won't be fixed by asking the same server via an alias.
      if (!result.answered) return null;
      final found = result.value;
      if (found == null) continue;
      if ((malId != null && found.ids.malId != null &&
              malId != found.ids.malId) ||
          (aniListId != null && found.ids.aniListId != null &&
              aniListId != found.ids.aniListId)) {
        continue;
      }
      return found.artwork;
    }
    return null;
  }

  _AniZipHeroArt _parseAniZip(Map<String, dynamic> data) {
    String? logo;
    String? wide;
    var widePriority = 0;
    final images = data['images'];
    if (images is List) {
      for (final image in images) {
        if (image is! Map) continue;
        final type = image['coverType'];
        final normalized = type is String ? type.trim().toLowerCase() : '';
        final priority = switch (normalized) {
          'clearlogo' => -1,
          'fanart' => 3,
          'background' => 2,
          'banner' => 1,
          _ => 0,
        };
        if (priority == -1 ? logo != null : priority <= widePriority) continue;
        final url = _heroUrl(image['url']);
        if (url == null) continue;
        if (priority == -1) logo ??= url;
        if (priority > widePriority) {
          wide = url;
          widePriority = priority;
        }
        if (logo != null && widePriority == 3) break;
      }
    }
    final mappings = data['mappings'];
    return (
      artwork: (logoUrl: logo, bannerUrl: wide),
      ids: (
        aniListId: mappings is Map ? _heroId(mappings['anilist_id']) : null,
        malId: mappings is Map ? _heroId(mappings['mal_id']) : null,
      ),
    );
  }

  Future<_HeroSource<String>> _bannerFromAniList(
    ArtworkFallbackService service,
    _HeroWorkIds ids,
  ) async {
    const failed = (value: null, answered: false);
    const missing = (value: null, answered: true);
    const document = r'''
query AnimeHeroBanner($id: Int, $malId: Int) {
  Media(id: $id, idMal: $malId, type: ANIME) { id idMal type bannerImage }
}
''';
    final cancel = CancelToken();
    try {
      final response = await service._dio
          .post<Map<String, dynamic>>(
            'https://graphql.anilist.co',
            data: <String, dynamic>{
              'query': document,
              'variables': <String, int>{
                'id': ?ids.aniListId,
                'malId': ?ids.malId,
              },
            },
            options: Options(
              contentType: Headers.jsonContentType,
              followRedirects: false,
              receiveTimeout: _timeout,
              extra: const {kStaleConnectionRetriedExtra: true},
            ),
            cancelToken: cancel,
          )
          .timeout(_timeout);
      if (response.statusCode == 404) return missing;
      if (response.statusCode case final int status
          when status < 200 || status >= 300) {
        return failed;
      }
      final errors = response.data?['errors'];
      if (errors != null && (errors is! List || errors.isNotEmpty)) {
        return failed;
      }
      final data = response.data?['data'];
      if (data is! Map || !data.containsKey('Media')) return failed;
      final media = data['Media'];
      if (media is! Map ||
          media['type'] != 'ANIME' ||
          _heroId(media['id']) == null ||
          (ids.aniListId != null && _heroId(media['id']) != ids.aniListId) ||
          (ids.malId != null && _heroId(media['idMal']) != ids.malId)) {
        return missing;
      }
      return (value: _heroUrl(media['bannerImage']), answered: true);
    } on DioException catch (error) {
      return error.response?.statusCode == 404 ? missing : failed;
    } on TimeoutException {
      cancel.cancel();
      return failed;
    }
  }
}
