import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/animewitcher_comment_models.dart';
import '../domain/entity/multimedia_item.dart';
import 'animap_service.dart';
import 'anime_logo_season_fallback.dart';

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
  bool verifiedNativeImdb,
  bool allowSeriesFallback,
  String? bannerUrl,
  bool includeBanner,
});

AnimeHeroArtworkRequest animeHeroArtworkRequest(
  MultimediaItem item, {
  bool includeBanner = false,
}) {
  final ids = _heroItemIds(item);
  final direct = _explicitHeroImdb(item);
  final backs = includeBanner
      ? animeCinematicNativeArtworkCandidates(item, portrait: false)
      : const <({String url, bool isPoster})>[];
  return (
    aniListId: ids.aniListId,
    malId: ids.malId,
    // Old item.logoUrl may have come from AniZip; never treat it as Cinemeta.
    logoUrl: null,
    imdbId: direct,
    verifiedNativeImdb:
        direct != null && item.syncData?[nativeAnimeImdbSyncKey] == direct,
    allowSeriesFallback:
        item.contentType != MultimediaContentType.movie &&
        !const {'movie', 'film', 'فيلم', 'فلم'}.contains(
          (item.catalogType ?? item.syncData?['awType'])?.trim().toLowerCase(),
        ),
    bannerUrl: backs.isEmpty ? null : backs.first.url,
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
      return _resolveLogoArtwork(maps, request, () {
        if (!ref.mounted || !maps.hasLocalCatalogue) return Future.value(null);
        return ref
            .read(animeLogoSeasonFallbackProvider)
            .resolve(animeLogoSeasonRequest(request));
      });
    });

// Cinematic backdrops use only artwork already supplied by the native
// catalogue. A known missing marker must never fall back to external art.
bool _nativeProvider(MultimediaItem item) => const {
  animeWitcherNativeProviderId,
  'animewitcher',
  'anime witcher',
}.contains(item.provider?.trim().toLowerCase());

final _storyblokStoredSize = RegExp(r'^([0-9]+)x([0-9]+)$');

String? _nativeCinematicBanner(MultimediaItem item) {
  final marker = item.syncData?[nativeAnimeBannerSyncKey];
  if (marker == null && !_nativeProvider(item)) return null;
  final banner = nativeAnimeArtworkUrl(marker ?? item.bannerUrl);
  if (banner == null) return null;
  // Older DTOs used a portrait as the banner when no true cover existed.
  if (marker == null &&
      (banner == item.posterUrl.trim() || banner == item.fullPosterUrl?.trim()))
    return null;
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

String? _nativeCinematicPoster(MultimediaItem item) {
  final marker = item.syncData?[nativeAnimePosterSyncKey];
  if (marker != null) return nativeAnimeArtworkUrl(marker);
  if (!_nativeProvider(item)) return null;
  // The legacy native DTO could embed AniList in either field. Reject
  // enrichment hosts while retaining native-selected cached posters.
  return nativeAnimeArtworkUrl(item.fullPosterUrl) ??
      nativeAnimeArtworkUrl(item.posterUrl);
}

/// Ordered native artwork choices. On image decode failure the widget can
/// try the other orientation; it must not start an external image lookup.
List<({String url, bool isPoster})> animeCinematicNativeArtworkCandidates(
  MultimediaItem item, {
  required bool portrait,
}) {
  if (!_heroAnimeNamespace(item.contentType)) return const [];
  final poster = _nativeCinematicPoster(item);
  final banner = _nativeCinematicBanner(item);
  final choices = <({String url, bool isPoster})>[
    if (portrait) ...[
      if (poster != null) (url: poster, isPoster: true),
      if (banner != null && banner != poster) (url: banner, isPoster: false),
    ] else ...[
      if (banner != null) (url: banner, isPoster: false),
      if (poster != null && poster != banner) (url: poster, isPoster: true),
    ],
  ];
  return choices;
}

/// Legacy family API retained as a native-only read for callers/tests.
/// It never invokes an external metadata or image service.
typedef AnimeCinematicImageRequest = ({
  int? aniListId,
  int? malId,
  bool portrait,
  String? nativeBannerUrl,
  String? nativePosterUrl,
});

AnimeCinematicImageRequest animeCinematicImageRequest(
  MultimediaItem item, {
  required bool portrait,
  bool skipNativeBanner = false,
}) {
  final ids = _heroItemIds(item);
  return (
    aniListId: ids.aniListId,
    malId: ids.malId,
    portrait: portrait,
    nativeBannerUrl: skipNativeBanner ? null : _nativeCinematicBanner(item),
    nativePosterUrl: _nativeCinematicPoster(item),
  );
}

final animeCinematicImageProvider = FutureProvider.autoDispose
    .family<String?, AnimeCinematicImageRequest>(
      (ref, request) => request.portrait
          ? request.nativePosterUrl ?? request.nativeBannerUrl
          : request.nativeBannerUrl ?? request.nativePosterUrl,
    );

AnimeLogoSeasonRequest animeLogoSeasonRequest(
  AnimeHeroArtworkRequest request,
) => (
  malId: request.malId,
  aniListId: request.aniListId,
  declaredImdb: request.imdbId,
);

typedef _HeroWorkIds = ({int? aniListId, int? malId});

Future<AnimeHeroArtwork> _resolveLogoArtwork(
  AniMapService maps,
  AnimeHeroArtworkRequest request,
  Future<AnimeLogoSeasonIds?> Function() seasonFallback,
) async {
  var id = await maps.resolveLogoImdbId(
    malId: request.malId,
    aniListId: request.aniListId,
    declared: request.imdbId,
    verifiedNativeImdb: request.verifiedNativeImdb,
    allowSeriesFallback: request.allowSeriesFallback,
    waitForPendingRefresh: true,
  );
  if (id == null &&
      request.imdbId == null &&
      request.allowSeriesFallback &&
      (request.malId != null || request.aniListId != null)) {
    id = (await seasonFallback())?.imdbId;
  }
  // Cinemeta exposes only one provider-chosen logo per IMDb title. The
  // widget decodes it and handles missing/failed assets; no metadata fetch.
  final logo = id == null
      ? null
      : 'https://images.metahub.space/logo/medium/$id/img';
  return (
    logoUrl: logo,
    bannerUrl: request.includeBanner ? request.bannerUrl : null,
  );
}
