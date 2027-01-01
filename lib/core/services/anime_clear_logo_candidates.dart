import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/animewitcher_comment_models.dart';
import '../domain/entity/multimedia_item.dart';
import 'animap_service.dart';
import 'anime_hero_artwork.dart';
import 'anime_logo_settings.dart';
import 'anime_logo_season_fallback.dart';
import 'external_clear_logo_service.dart';

/// Public configuration projection contains source names, never secrets. The
/// identity token makes a user-initiated configuration change a new reveal.
final class AnimeClearLogoPlan {
  AnimeClearLogoPlan._(this.sources, {this.pending = false});

  final List<AnimeLogoSource> sources;
  final bool pending;
  final Object revision = Object();

  bool get usesExternalSources =>
      sources.any((source) => source != AnimeLogoSource.cinemeta);
}

bool _usable(String? value) => value != null && value.trim().isNotEmpty;

final animeClearLogoPlanProvider = Provider.autoDispose<AnimeClearLogoPlan>((
  ref,
) {
  final state = ref.watch(animeLogoSettingsProvider);
  final settings = state.value;
  if (settings == null) {
    return AnimeClearLogoPlan._(const [
      AnimeLogoSource.cinemeta,
    ], pending: state.isLoading);
  }
  final available = <AnimeLogoSource>{
    for (final source in settings.order)
      if (switch (source) {
        AnimeLogoSource.tmdb => _usable(settings.tmdbCredential),
        AnimeLogoSource.tvdb => _usable(settings.tvdbApiKey),
        AnimeLogoSource.cinemeta => true,
      })
        source,
    AnimeLogoSource.cinemeta,
  };
  return AnimeClearLogoPlan._(List.unmodifiable(available));
});

typedef AnimeClearLogoWork = ({
  AnimeHeroArtworkRequest artwork,
  bool? nativeIsMovie,
});

AnimeClearLogoWork animeClearLogoWork(MultimediaItem item) => (
  artwork: animeHeroArtworkRequest(item),
  nativeIsMovie: _nativeMediaKind(item),
);

bool? _nativeMediaKind(MultimediaItem item) {
  final native = const {
    animeWitcherNativeProviderId,
    'animewitcher',
    'anime witcher',
  }.contains(item.provider?.trim().toLowerCase());
  if (!native) return null;
  switch (item.contentType) {
    case MultimediaContentType.movie:
      return true;
    case MultimediaContentType.series:
      return false;
    case MultimediaContentType.anime:
      // Native Anime Witcher uses "anime" as a generic type when the raw
      // record omits its format. It alone does not classify an untyped ID.
      final hint = (item.catalogType ?? item.syncData?['awType'])
          ?.trim()
          .toLowerCase();
      return switch (hint) {
        'tv' || 'tv series' || 'series' || 'مسلسل' || 'تلفزيوني' => false,
        'movie' || 'film' || 'فيلم' || 'فلم' => true,
        _ => null,
      };
    default:
      return null;
  }
}

typedef _Target = ({int id, bool isMovie});

_Target? _tmdbTarget(AniMapMatch row, bool? nativeIsMovie) {
  final candidates = row.tmdb.where(
    (target) =>
        nativeIsMovie == null ||
        (target.type == AniMapMediaType.movie) == nativeIsMovie,
  );
  final iterator = candidates.iterator;
  if (!iterator.moveNext()) return null;
  final target = iterator.current;
  if (iterator.moveNext()) return null;
  // A shared series ID is appropriate for show artwork, never playback.
  return (id: target.id, isMovie: target.type == AniMapMediaType.movie);
}

_Target? _tvdbTarget(AniMapMatch row, bool? nativeIsMovie) {
  if (row.tvdbIds.length != 1) return null;
  // TVDB aliases are not typed. Exact native kind or one consistent
  // typed TMDB kind is needed to choose the API endpoint. Conflicting
  // evidence or multiple untyped aliases are not a basis for a guess.
  bool? kind = nativeIsMovie;
  for (final target in row.tmdb) {
    final isMovie = target.type == AniMapMediaType.movie;
    if (kind != null && kind != isMovie) return null;
    kind = isMovie;
  }
  return kind == null ? null : (id: row.tvdbIds.single, isMovie: kind);
}

bool _sameCredentials(AnimeLogoSettings? a, AnimeLogoSettings? b) =>
    a?.tmdbCredential == b?.tmdbCredential &&
    a?.tvdbApiKey == b?.tvdbApiKey &&
    a?.tvdbPin == b?.tvdbPin;

/// Installed once only if an actual mapped external request needs the
/// client. Credential removal clears its token/cache even if that source
/// will be skipped on future selections. Reorder alone keeps the cache.
final _configuredExternalClearLogoServiceProvider =
    Provider<ExternalClearLogoService>((ref) {
      final service = ref.watch(externalClearLogoServiceProvider);
      ref.listen(animeLogoSettingsProvider, (previous, next) {
        if (!_sameCredentials(previous?.value, next.value)) {
          service.clearCredentials();
        }
      });
      return service;
    });

/// A mounted work shares source futures (including empty results) as
/// the carousel moves it into the outgoing transition. No image bytes
/// are loaded here. On the last unmount the per-work futures are released.
final class AnimeClearLogoSession {
  AnimeClearLogoSession._(this._load);

  final Future<List<String>> Function(AnimeLogoSource) _load;
  final Object revision = Object();
  final _futures = <AnimeLogoSource, Future<List<String>>>{};

  Future<List<String>> candidates(AnimeLogoSource source) =>
      _futures.putIfAbsent(source, () async {
        try {
          return await _load(source);
        } catch (_) {
          // A provider denial, offline request or malformed response is
          // an unavailable source, never a blocker for the next provider.
          return const [];
        }
      });
}

final animeClearLogoSessionProvider = Provider.autoDispose
    .family<AnimeClearLogoSession, AnimeClearLogoWork>((ref, work) {
      final settings =
          ref.watch(animeLogoSettingsProvider).value ??
          const AnimeLogoSettings();
      Future<AniMapMatch?>? pendingMapping;
      return AnimeClearLogoSession._((source) async {
        if (!ref.mounted) return const [];
        if (source == AnimeLogoSource.cinemeta) {
          final provider = animeHeroArtworkProvider(work.artwork);
          // Keep the auto-dispose Cinemeta lookup behind this mounted
          // session until its result, and through an outgoing slide.
          ref.listen(provider, (_, _) {});
          final artwork = await ref.read(provider.future);
          final logo = artwork.logoUrl;
          return logo == null || logo.isEmpty ? const [] : [logo];
        }

        final credential = switch (source) {
          AnimeLogoSource.tmdb => settings.tmdbCredential,
          AnimeLogoSource.tvdb => settings.tvdbApiKey,
          AnimeLogoSource.cinemeta => null,
        };
        if (!_usable(credential)) return const [];
        final request = work.artwork;
        if (request.malId == null && request.aniListId == null) {
          return const [];
        }
        final maps = ref.read(aniMapServiceProvider);
        final row = await (pendingMapping ??= maps.lookup(
          malId: request.malId,
          aniListId: request.aniListId,
          waitForPendingRefresh: true,
        ));
        if (!ref.mounted ||
            !identical(ref.read(animeLogoSettingsProvider).value, settings)) {
          // A work that was awaiting its map must not revive a credential
          // after the user cleared it or changed the source order.
          return const [];
        }
        var target = row == null
            ? null
            : source == AnimeLogoSource.tmdb
            ? _tmdbTarget(row, work.nativeIsMovie)
            : _tvdbTarget(row, work.nativeIsMovie);
        if (target == null &&
            maps.hasLocalCatalogue &&
            request.allowSeriesFallback &&
            work.nativeIsMovie != true) {
          final related = await ref
              .read(animeLogoSeasonFallbackProvider)
              .resolve(animeLogoSeasonRequest(request));
          final id = source == AnimeLogoSource.tmdb
              ? related?.tmdbTvId
              : related?.tvdbSeriesId;
          if (id != null) target = (id: id, isMovie: false);
        }
        if (target == null ||
            !ref.mounted ||
            !identical(ref.read(animeLogoSettingsProvider).value, settings)) {
          return const [];
        }
        final service = ref.read(_configuredExternalClearLogoServiceProvider);
        return source == AnimeLogoSource.tmdb
            ? service.tmdbLogos(
                id: target.id,
                isMovie: target.isMovie,
                credential: credential!,
              )
            : service.tvdbLogos(
                id: target.id,
                isMovie: target.isMovie,
                apiKey: credential!,
                pin: settings.tvdbPin,
              );
      });
    });
