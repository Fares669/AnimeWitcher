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
const _cover = 'https://example.test/anilist-cover.jpg';
const _aniBanner = 'https://example.test/anilist-banner.jpg';

MultimediaItem _item({
  String? imdb,
  bool ambiguous = false,
  String? banner = _banner,
  MultimediaContentType type = MultimediaContentType.anime,
  Map<String, String> extraSync = const {},
}) => MultimediaItem(
  title: 'Fixture',
  url: 'https://example.test/title',
  posterUrl: 'https://example.test/poster.jpg',
  bannerUrl: banner,
  // This may have been stored by an older source, but must never override
  // Cinemeta or defeat text fallback when Cinemeta has no exact ID.
  logoUrl: 'https://api.ani.zip/old-logo.png',
  imdbId: imdb,
  provider: animeWitcherNativeProviderId,
  contentType: type,
  nativeCatalogueIds: (
    malId: _mal,
    aniListId: _ani,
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
  expect(await maps.resolveImdbId(malId: _mal), 'tt48276204');

  final artwork = FirestoreWireAdapter((request) {
    // No AniZip/metadata/logo asset bytes fetched by provider. Only the exact
    // orientation's AniList artwork lookup is allowed.
    expect(request.uri.host, 'graphql.anilist.co');
    expect(request.method, 'POST');
    final body = request.data as Map;
    expect(body['variables'], {'id': _ani, 'malId': _mal});
    return ResponseBody.fromString(
      jsonEncode({
        'data': {
          'Media': {
            'id': _ani,
            'idMal': _mal,
            'type': 'ANIME',
            'bannerImage': _aniBanner,
            'coverImage': {'extraLarge': _cover},
          },
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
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
      'visible hero uses immediate text fallback while cold-launch mapping refreshes (success=$success)',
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
        expect((await container.read(provider.future)).logoUrl, isNull);
        expect(
          adapter.requests,
          isEmpty,
          reason: 'artwork must never start export',
        );
        final refreshing = maps.refreshOnLaunch();
        await entered.future;
        expect((await container.read(provider.future)).logoUrl, isNull);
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

  test('portrait uses AniList cover; native landscape prefers true banner; fallback shares exact response', () async {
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
      [_cover, _banner, _aniBanner],
    );
    expect(fixture.art.requests, hasLength(1));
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
