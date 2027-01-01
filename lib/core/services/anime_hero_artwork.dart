import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/animewitcher_comment_models.dart';
import '../domain/entity/multimedia_item.dart';
import '../network/dio_client_provider.dart';
import '../network/stale_connection_retry.dart';
import 'animap_service.dart';

/// Keep the backdrop distinct from the title art. In particular, a poster
/// isn't a banner, and neither is an acceptable substitute for a ClearLogo.
typedef AnimeHeroArtwork = ({String? logoUrl, String? bannerUrl});

/// A small, value-equal family key. MultimediaItem's equality intentionally
/// ignores artwork, and passing a full resolved item would retain episodes.
typedef AnimeHeroArtworkRequest = ({
  int? aniListId,
  int? malId,
  String? logoUrl,
  String? imdbId,
  String? bannerUrl,
  bool includeBanner,
});

AnimeHeroArtworkRequest animeHeroArtworkRequest(
  MultimediaItem item, {
  bool includeBanner = false,
}) {
  final ids = _heroItemIds(item);
  final banner = includeBanner ? _heroUrl(item.bannerUrl) : null;
  final posterAsBanner =
      banner == item.posterUrl.trim() || banner == item.fullPosterUrl?.trim();
  return (
    aniListId: ids.aniListId,
    malId: ids.malId,
    // Old item.logoUrl may have come from AniZip; never treat it as Cinemeta.
    logoUrl: null,
    imdbId: _explicitHeroImdb(item),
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
      verified?.hasAmbiguousIds == true ||
      (verified == null && _heroConflictingAliases(item.syncData))) {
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
    aniListId: _heroSyncId(item.syncData, _heroAniAliases),
    malId: _heroSyncId(item.syncData, _heroMalAliases),
  );
}

const _heroAniAliases = [
  'aniList_id',
  'anilist_id',
  'aniListId',
  'anilistId',
  'anilist',
];
const _heroMalAliases = ['mal_id', 'malId', 'malID'];

bool _heroConflictingAliases(Map<String, String>? sync) {
  if (sync == null) return false;
  for (final aliases in [_heroAniAliases, _heroMalAliases]) {
    int? expected;
    for (final alias in aliases) {
      final raw = sync[alias]?.trim();
      if (raw == null || raw.isEmpty || raw == '0') continue;
      final id = _heroId(raw);
      if (id == null || (expected != null && id != expected)) return true;
      expected = id;
    }
  }
  return false;
}

final _heroDecimal = RegExp(r'^\d{1,10}$');

int? _heroId(Object? raw) {
  final text = raw is String ? raw.trim() : '';
  final id = raw is int
      ? raw
      : _heroDecimal.hasMatch(text)
      ? int.tryParse(text)
      : null;
  // GraphQL Int, also valid for AniMap's ID parameters.
  return id != null && id > 0 && id <= 2147483647 ? id : null;
}

String? _explicitHeroImdb(MultimediaItem item) {
  if (!_heroAnimeNamespace(item.contentType) ||
      item.nativeCatalogueIds?.hasAmbiguousIds == true ||
      (item.nativeCatalogueIds == null &&
          _heroConflictingAliases(item.syncData)))
    return null;
  final declared = <String?>[
    item.imdbId,
    item.syncData?['imdbId'],
    item.syncData?['imdb_id'],
    item.syncData?['awImdbId'],
  ];
  String? result;
  for (final raw in declared) {
    if (raw == null || raw.trim().isEmpty) continue;
    final canonical = _heroImdbId(raw);
    if (canonical == null || (result != null && result != canonical))
      return null;
    result = canonical;
  }
  return result;
}

String? _heroImdbId(String raw) {
  final id = raw.trim();
  if (!RegExp(r'^tt[0-9]{7,10}$').hasMatch(id)) return null;
  final number = int.tryParse(id.substring(2));
  if (number == null ||
      number <= 0 ||
      number > 0xffffffff ||
      'tt${number.toString().padLeft(7, '0')}' != id)
    return null;
  return id;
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
  logoUrl: null,
  bannerUrl: request.includeBanner ? request.bannerUrl : null,
);

bool _needsHeroLookup(AnimeHeroArtworkRequest request) =>
    request.aniListId != null ||
    request.malId != null ||
    request.imdbId != null;

/// An optional enrichment. The UI can show the existing backdrop and title
/// while loading, and watch only the active hero rather than a rail of tiles.
final animeHeroArtworkProvider = FutureProvider.autoDispose
    .family<AnimeHeroArtwork, AnimeHeroArtworkRequest>((ref, request) {
      if (!_needsHeroLookup(request)) return _localHeroArtwork(request);
      final resolver = ref.watch(_animeHeroArtworkResolverProvider);
      final maps = ref.watch(aniMapServiceProvider);
      // The first ready frame starts AniMap's existing cold-launch refresh
      // separately. An active hero must retry local resolution when a v1 or
      // absent cache is replaced, without waiting to paint its text fallback.
      // Register before the lookup; autoDispose tears down the listener.
      ref.onDispose(
        maps.listenToCatalogueChanges(() {
          if (ref.mounted) ref.invalidateSelf();
        }),
      );
      if (request.includeBanner && request.bannerUrl == null) {
        final dio = ref.watch(dioClientProvider);
        return resolver.resolve(maps, request, dio);
      }
      return resolver.resolve(maps, request, null);
    });

/// A separate orientation-aware artwork request leaves the logo lookup and
/// its Home carousel consumers unchanged. A banner is never used in portrait.
typedef AnimeCinematicImageRequest = ({
  int? aniListId,
  int? malId,
  bool portrait,
  String? nativeBannerUrl,
});

AnimeCinematicImageRequest animeCinematicImageRequest(
  MultimediaItem item, {
  required bool portrait,
  bool skipNativeBanner = false,
}) {
  final request = animeHeroArtworkRequest(item, includeBanner: !portrait);
  final native = const {
    animeWitcherNativeProviderId,
    'animewitcher',
    'anime witcher',
  }.contains(item.provider?.trim().toLowerCase());
  return (
    aniListId: request.aniListId,
    malId: request.malId,
    portrait: portrait,
    nativeBannerUrl:
        !portrait &&
            !skipNativeBanner &&
            native &&
            _heroAnimeNamespace(item.contentType)
        ? _nativeCinematicBanner(item, request.bannerUrl)
        : null,
  );
}

final _storyblokStoredSize = RegExp(r'^(\d+)x(\d+)$');

String? _nativeCinematicBanner(MultimediaItem item, String? legacyBanner) {
  final declared = item.syncData?[nativeAnimeBannerSyncKey];
  // Resolved native details explicitly distinguish a real cover from a
  // fallback. For older saved cards, only accept the non-poster banner
  // candidate; its stored Storyblok dimensions can further rule out posters.
  final banner = declared == null ? legacyBanner : _heroUrl(declared);
  if (banner == null) return null;
  final uri = Uri.tryParse(banner);
  if (uri?.host == 'a.storyblok.com') {
    final parts = uri!.pathSegments;
    if (parts.length >= 3 && parts.first == 'f') {
      final size = _storyblokStoredSize.firstMatch(parts[2]);
      final width = int.tryParse(size?.group(1) ?? '');
      final height = int.tryParse(size?.group(2) ?? '');
      if (width != null && height != null && width <= height) return null;
    }
  }
  return banner;
}

/// Exact AniList cover in portrait. In landscape, prefer the existing native
/// banner and use the exact AniList banner for missing/unloadable artwork.
/// Null means the caller should keep its original poster, not reuse the
/// other orientation's image. AniList does not expose a textless-cover flag.
final animeCinematicImageProvider = FutureProvider.autoDispose
    .family<String?, AnimeCinematicImageRequest>((ref, request) {
      if (!request.portrait && request.nativeBannerUrl != null) {
        return request.nativeBannerUrl;
      }
      if (request.aniListId == null && request.malId == null) return null;
      return ref
          .watch(_animeHeroArtworkResolverProvider)
          .cinematicImage(ref.watch(dioClientProvider), request);
    });

// The artwork cache retains no screen, episode metadata, or unbounded response.
final _animeHeroArtworkResolverProvider = Provider<_AnimeHeroArtworkResolver>(
  (ref) => _AnimeHeroArtworkResolver(),
);

typedef _HeroWorkIds = ({int? aniListId, int? malId});
typedef _HeroSource<T> = ({T? value, bool answered});

/// Keeps recent positive and negative image URL answers bounded. A timeout, rate limit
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

typedef _AniListHeroImages = ({String? poster, String? banner});

final class _AnimeHeroArtworkResolver {
  static const _timeout = Duration(seconds: 6);
  final _aniList = _HeroSourceCache<_HeroWorkIds, _AniListHeroImages>(
    hasArt: (images) => images.poster != null || images.banner != null,
  );

  Future<String?> cinematicImage(
    Dio dio,
    AnimeCinematicImageRequest request,
  ) async {
    final ids = (aniListId: request.aniListId, malId: request.malId);
    final images = await _aniListImages(dio, ids);
    return request.portrait ? images?.poster : images?.banner;
  }

  Future<_AniListHeroImages?> _aniListImages(Dio dio, _HeroWorkIds ids) async =>
      (await _aniList.read(ids, () => _imagesFromAniList(dio, ids))).value;

  Future<AnimeHeroArtwork> resolve(
    AniMapService maps,
    AnimeHeroArtworkRequest request,
    Dio? dio,
  ) async {
    // Independent futures so the native/AniList artwork need not wait for
    // the local ID file. Do not fetch Cinemeta's full episode metadata.
    final logo = _cinemetaLogo(maps, request);
    final needsBanner = request.includeBanner && request.bannerUrl == null;
    final ids = (aniListId: request.aniListId, malId: request.malId);
    final aniListBanner =
        needsBanner &&
            dio != null &&
            (ids.aniListId != null || ids.malId != null)
        ? (await _aniListImages(dio, ids))?.banner
        : null;
    return (
      logoUrl: await logo,
      bannerUrl: request.includeBanner
          ? request.bannerUrl ?? aniListBanner
          : null,
    );
  }

  Future<String?> _cinemetaLogo(
    AniMapService maps,
    AnimeHeroArtworkRequest request,
  ) async {
    final id = await maps.resolveImdbId(
      malId: request.malId,
      aniListId: request.aniListId,
      declared: request.imdbId,
    );
    if (id == null) return null;
    // Cinemeta's published Meta Object has a single logo URL, not a
    // language-tagged candidate set. Its official metadata image service
    // returns one provider-chosen logo per IMDb title. The user accepted
    // that behaviour. Don't pretend query parameters select languages and
    // don't request image bytes until an active logo widget displays it.
    return 'https://images.metahub.space/logo/medium/$id/img';
  }

  Future<_HeroSource<_AniListHeroImages>> _imagesFromAniList(
    Dio dio,
    _HeroWorkIds ids,
  ) async {
    const failed = (value: null, answered: false);
    const missing = (value: null, answered: true);
    const document = r'''
query AnimeHeroImages($id: Int, $malId: Int) {
  Media(id: $id, idMal: $malId, type: ANIME) {
    id idMal type bannerImage
    coverImage { extraLarge large medium }
  }
}
''';
    final cancel = CancelToken();
    try {
      final response = await dio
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
      final cover = media['coverImage'];
      String? poster;
      if (cover is Map) {
        for (final size in const ['extraLarge', 'large', 'medium']) {
          poster = _heroUrl(cover[size]);
          if (poster != null) break;
        }
      }
      return (
        value: (poster: poster, banner: _heroUrl(media['bannerImage'])),
        answered: true,
      );
    } on DioException catch (error) {
      return error.response?.statusCode == 404 ? missing : failed;
    } on TimeoutException {
      cancel.cancel();
      return failed;
    }
  }
}
