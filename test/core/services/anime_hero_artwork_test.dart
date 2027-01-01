import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/services/animap_service.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

const _mal = 55843;
const _ani = 166686;
const _logo = 'https://images.metahub.space/logo/medium/tt48276204/img';
const _banner = 'https://example.test/native-banner.jpg';
const _cover = 'https://example.test/poster.jpg';
const _legacyExternal = 'https://s4.anilist.co/file/cover.jpg';

MultimediaItem _item({
  String? imdb,
  int mal = _mal,
  int ani = _ani,
  String poster = _cover,
  String? fullPoster,
  bool ambiguous = false,
  String? banner = _banner,
  MultimediaContentType type = MultimediaContentType.anime,
  Map<String, String> extraSync = const {},
}) => MultimediaItem(
  title: 'Fixture',
  url: 'https://example.test/title',
  posterUrl: poster,
  fullPosterUrl: fullPoster,
  bannerUrl: banner,
  // This may have been stored by an older source, but must never override
  // Cinemeta or defeat text fallback when Cinemeta has no exact ID.
  logoUrl: 'https://api.ani.zip/old-logo.png',
  imdbId: imdb,
  provider: animeWitcherNativeProviderId,
  contentType: type,
  nativeCatalogueIds: (
    malId: mal,
    aniListId: ani,
    hasAmbiguousIds: ambiguous,
  ),
  syncData: extraSync,
);

Future<({ProviderContainer container, FirestoreWireAdapter art})>
_fixture() async {
  final dir = await Directory.systemTemp.createTemp('cinemeta_artwork_test');
  addTearDown(() => dir.delete(recursive: true));
  final mapAdapter = FirestoreWireAdapter((request) {
    expect(request.uri.host, 'animap.id');
    return ResponseBody.fromString(
      jsonEncode([
        {
          'mal_id': _mal,
          'anilist_id': [_ani],
          'imdb_id': ['tt48276204'],
        },
        {
          'mal_id': _mal + 1,
          'anilist_id': [_ani + 1],
          'imdb_id': ['tt48276204'],
        },
      ]),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  });
  final mapDio = Dio()..httpClientAdapter = mapAdapter;
  addTearDown(mapDio.close);
  final maps = AniMapService(
    dio: mapDio,
    directory: () async => dir,
    minimumRows: 1,
  );
  await maps.refreshOnLaunch();
  expect(await maps.resolveImdbId(malId: _mal), isNull);
  expect(await maps.resolveLogoImdbId(malId: _mal), 'tt48276204');

  final artwork = FirestoreWireAdapter((request) {
    throw StateError('Cinematic art must not fetch external metadata: ${request.uri}');
  });
  final artDio = Dio()..httpClientAdapter = artwork;
  addTearDown(artDio.close);
  final container = ProviderContainer(
    overrides: [
      aniMapServiceProvider.overrideWithValue(maps),
      dioClientProvider.overrideWithValue(artDio),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, art: artwork);
}

void main() {
  for (final success in [true, false]) {
    test(
      'visible hero stays pending while scheduled cold-launch mapping refreshes (success=$success)',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'cinemeta_lazy_map_test',
        );
        addTearDown(() => dir.delete(recursive: true));
        final entered = Completer<void>();
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        final adapter = FirestoreWireAdapter((request) async {
          expect(request.uri.host, 'animap.id');
          entered.complete();
          await release.future;
          return ResponseBody.fromString(
            success
                ? jsonEncode([
                    {
                      'mal_id': _mal,
                      'anilist_id': [_ani],
                      'imdb_id': ['tt48276204'],
                    },
                  ])
                : 'offline',
            success ? 200 : 503,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });
        final dio = Dio()..httpClientAdapter = adapter;
        addTearDown(dio.close);
        final maps = AniMapService(
          dio: dio,
          directory: () async => dir,
          minimumRows: 1,
          expectStartupRefresh: true,
        );
        final container = ProviderContainer(
          overrides: [aniMapServiceProvider.overrideWithValue(maps)],
        );
        addTearDown(container.dispose);
        final provider = animeHeroArtworkProvider(
          animeHeroArtworkRequest(_item()),
        );
        final arrived = Completer<String>();
        final subscription = container.listen(provider, (_, next) {
          final logo = next.asData?.value.logoUrl;
          if (logo != null && !arrived.isCompleted) arrived.complete(logo);
        });
        addTearDown(subscription.close);
        expect(container.read(provider).isLoading, isTrue);
        expect(
          adapter.requests,
          isEmpty,
          reason: 'artwork must never start export',
        );
        final refreshing = maps.refreshOnLaunch();
        await entered.future;
        expect(container.read(provider).isLoading, isTrue);
        release.complete();
        await refreshing;
        if (success) {
          expect(
            await arrived.future.timeout(const Duration(seconds: 5)),
            _logo,
          );
          expect((await container.read(provider.future)).logoUrl, _logo);
        } else {
          expect((await container.read(provider.future)).logoUrl, isNull);
          expect(arrived.isCompleted, isFalse);
        }
        expect(adapter.requests, hasLength(1));
      },
    );
  }

  test('active hero resolves local IMDb to one Cinemeta image, no network metadata or legacy logo', () async {
    final fixture = await _fixture();
    final container = fixture.container;
    final request = animeHeroArtworkRequest(_item(), includeBanner: true);
    expect(request.logoUrl, isNull);
    final provider = animeHeroArtworkProvider(request);
    final sub = container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    expect(await container.read(provider.future), (
      logoUrl: _logo,
      bannerUrl: _banner,
    ));
    expect(fixture.art.requests, isEmpty);
    final secondSeason = animeHeroArtworkProvider(
      animeHeroArtworkRequest(_item(mal: _mal + 1, ani: _ani + 1)),
    );
    final seasonSub = container.listen(secondSeason, (_, _) {});
    addTearDown(seasonSub.close);
    expect((await container.read(secondSeason.future)).logoUrl, _logo);

    final direct = animeHeroArtworkProvider(
      animeHeroArtworkRequest(_item(imdb: 'tt48276204')),
    );
    final ds = container.listen(direct, (_, _) {});
    addTearDown(ds.close);
    expect((await container.read(direct.future)).logoUrl, _logo);
    expect(fixture.art.requests, isEmpty);

    final conflicting = animeHeroArtworkProvider(
      animeHeroArtworkRequest(_item(imdb: 'tt0000001')),
    );
    final cs = container.listen(conflicting, (_, _) {});
    addTearDown(cs.close);
    expect((await container.read(conflicting.future)).logoUrl, isNull);
    final ambiguous = animeHeroArtworkProvider(
      animeHeroArtworkRequest(_item(imdb: 'tt48276204', ambiguous: true)),
    );
    final ambSub = container.listen(ambiguous, (_, _) {});
    addTearDown(ambSub.close);
    expect((await container.read(ambiguous.future)).logoUrl, isNull);
    expect(fixture.art.requests, isEmpty);
  });

  test('portrait and landscape use only native-selected artwork, with local orientation fallback', () async {
    final fixture = await _fixture();
    final container = fixture.container;
    final portrait = animeCinematicImageProvider(
      animeCinematicImageRequest(_item(), portrait: true),
    );
    final landscape = animeCinematicImageProvider(
      animeCinematicImageRequest(_item(), portrait: false),
    );
    final fallback = animeCinematicImageProvider(
      animeCinematicImageRequest(
        _item(extraSync: {nativeAnimeBannerSyncKey: ''}),
        portrait: false,
      ),
    );
    final subscriptions = [
      container.listen(portrait, (_, _) {}),
      container.listen(landscape, (_, _) {}),
      container.listen(fallback, (_, _) {}),
    ];
    addTearDown(() {
      for (final sub in subscriptions) {
        sub.close();
      }
    });
    expect(
      await Future.wait([
        container.read(portrait.future),
        container.read(landscape.future),
        container.read(fallback.future),
      ]),
      [_cover, _banner, _cover],
    );
    expect(fixture.art.requests, isEmpty);
  });

  test('native markers take precedence; known missing markers reject legacy AniList and preserve native fallback', () async {
    final fixture = await _fixture();
    final explicit = _item(
      poster: _legacyExternal,
      fullPoster: _legacyExternal,
      extraSync: {nativeAnimePosterSyncKey: _cover, nativeAnimeBannerSyncKey: _banner},
    );
    expect(animeCinematicNativeArtworkCandidates(explicit, portrait: true), [
      (url: _cover, isPoster: true), (url: _banner, isPoster: false),
    ]);
    expect(animeCinematicNativeArtworkCandidates(explicit, portrait: false), [
      (url: _banner, isPoster: false), (url: _cover, isPoster: true),
    ]);
    final missing = _item(
      poster: _legacyExternal,
      fullPoster: _cover,
      extraSync: {nativeAnimePosterSyncKey: '', nativeAnimeBannerSyncKey: ''},
    );
    expect(animeCinematicNativeArtworkCandidates(missing, portrait: true), isEmpty);
    final legacy = _item(poster: _legacyExternal, fullPoster: _cover);
    expect(animeCinematicNativeArtworkCandidates(legacy, portrait: true).first.url, _cover);
    final noNative = _item(
      poster: _legacyExternal, fullPoster: _legacyExternal,
      banner: _legacyExternal,
    );
    expect(animeCinematicNativeArtworkCandidates(noNative, portrait: false), isEmpty);
    final provider = animeHeroArtworkProvider(
      animeHeroArtworkRequest(noNative, includeBanner: true),
    );
    final sub = fixture.container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    expect(await fixture.container.read(provider.future), (
      logoUrl: _logo, bannerUrl: null,
    ));
    expect(fixture.art.requests, isEmpty);
  });

  test(
    'manga cannot use cinematic artwork or even an explicit IMDb alias',
    () async {
      final fixture = await _fixture();
      final item = _item(imdb: 'tt48276204', type: MultimediaContentType.manga);
      expect(supportsCinematicAnimeArtwork(item), isFalse);
      final provider = animeHeroArtworkProvider(animeHeroArtworkRequest(item));
      final sub = fixture.container.listen(provider, (_, _) {});
      addTearDown(sub.close);
      expect((await fixture.container.read(provider.future)).logoUrl, isNull);
      expect(fixture.art.requests, isEmpty);
    },
  );
}
