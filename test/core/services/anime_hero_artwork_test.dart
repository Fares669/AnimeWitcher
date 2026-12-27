import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _poster = 'https://fixture.invalid/poster.jpg';
const _logo = 'https://fixture.invalid/clearlogo.png';
const _banner = 'https://fixture.invalid/banner.jpg';
const _background = 'https://fixture.invalid/background.jpg';
const _fanart = 'https://fixture.invalid/fanart.jpg';

MultimediaItem _item({
  Map<String, String>? ids = const {'mal_id': '34572', 'anilist_id': '97940'},
  MultimediaContentType type = MultimediaContentType.anime,
  String? source,
  String? banner,
  String? logo,
  NativeAnimeCatalogueIds? verified,
}) => MultimediaItem(
  title: 'Fixture anime',
  url: 'https://fixture.invalid/work',
  posterUrl: _poster,
  bannerUrl: banner,
  logoUrl: logo,
  contentType: type,
  provider: source,
  syncData: ids,
  nativeCatalogueIds: verified,
);

Map<String, dynamic> _zip({int mal = 34572, int aniList = 97940}) => {
  'mappings': {'mal_id': mal, 'anilist_id': aniList},
  'images': [
    {'coverType': 'poster', 'url': _poster},
    {'coverType': 'Clearlogo', 'url': 'javascript:invalid'},
    {'coverType': 'ClearLogo', 'url': ' $_logo '},
    {'coverType': 'Banner', 'url': _banner},
    {'coverType': 'Background', 'url': _background},
    {'coverType': 'Fanart', 'url': _fanart},
  ],
};

Map<String, dynamic> _aniList({int id = 97940, String? banner}) => {
  'data': {
    'Media': {'id': id, 'idMal': 34572, 'type': 'ANIME', 'bannerImage': banner},
  },
};

class _Sources {
  _Sources(
    FutureOr<({int status, Map<String, dynamic>? data})> Function(RequestOptions)
    handle,
  ) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          calls.add(request);
          final result = await handle(request);
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: request,
              statusCode: result.status,
              data: result.data,
            ),
          );
        },
      ),
    );
    addTearDown(() => dio.close(force: true));
  }

  final dio = Dio();
  final calls = <RequestOptions>[];

  ArtworkFallbackService get service =>
      ArtworkFallbackService(dio, MemoryStorageService());
}

void main() {
  test('value-equal family keys retain exact IDs and actual artwork changes', () {
    final seed = _item(banner: _poster);
    final first = animeHeroArtworkRequest(seed, includeBanner: true);
    expect(
      first.bannerUrl,
      isNull,
      reason: 'a route poster is not a widescreen banner',
    );
    expect(first.aniListId, 97940);
    expect(first.malId, 34572);
    expect(first, animeHeroArtworkRequest(_item(), includeBanner: true));
    expect(
      first,
      isNot(
        animeHeroArtworkRequest(
          seed.copyWith(logoUrl: _logo),
          includeBanner: true,
        ),
      ),
    );
    expect(
      animeHeroArtworkRequest(
        _item(ids: const {'mal_id': '34572', 'malId': '62002'}),
      ).malId,
      isNull,
    );
    const verified = (aniListId: 1, malId: 2, hasAmbiguousIds: false);
    expect(animeHeroArtworkRequest(_item(verified: verified)).malId, 2);
    expect(
      animeHeroArtworkRequest(
        _item(verified: const (aniListId: 1, malId: 2, hasAmbiguousIds: true)),
      ).aniListId,
      isNull,
    );
    final manga = _item(type: MultimediaContentType.manga);
    expect(supportsCinematicAnimeArtwork(manga), isFalse);
    expect(animeHeroArtworkRequest(manga).malId, isNull);
    expect(
      supportsCinematicAnimeArtwork(
        _item(ids: null, type: MultimediaContentType.movie, source: 'anime3rb'),
      ),
      isTrue,
    );
    expect(
      supportsCinematicAnimeArtwork(
        _item(ids: null, type: MultimediaContentType.movie),
      ),
      isFalse,
    );
  });

  test('complete local artwork and missing IDs do not request anything', () async {
    final sources = _Sources((_) => (status: 500, data: null));
    final service = sources.service;
    final local = animeHeroArtworkRequest(
      _item(logo: _logo, banner: _banner),
      includeBanner: true,
    );
    expect(
      await service.heroArtworkFor(local),
      (logoUrl: _logo, bannerUrl: _banner),
    );
    final noId = animeHeroArtworkRequest(_item(ids: null), includeBanner: true);
    expect(await service.heroArtworkFor(noId), (logoUrl: null, bannerUrl: null));
    expect(sources.calls, isEmpty);
  });

  test('Home and Details share the ClearLogo request and prefer exact AniList wide art', () async {
    final finishZip = Completer<void>();
    final startingZip = Completer<void>();
    final sources = _Sources((request) async {
      if (request.uri.host == 'api.ani.zip') {
        if (!startingZip.isCompleted) startingZip.complete();
        await finishZip.future;
        return (status: 200, data: _zip());
      }
      return (status: 200, data: _aniList(banner: _banner));
    });
    final container = ProviderContainer(
      overrides: [
        dioClientProvider.overrideWithValue(sources.dio),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
    );
    addTearDown(container.dispose);
    final home = animeHeroArtworkProvider(animeHeroArtworkRequest(_item()));
    final details = animeHeroArtworkProvider(
      animeHeroArtworkRequest(_item(), includeBanner: true),
    );
    final homeState = container.listen(home, (_, _) {});
    final detailsState = container.listen(details, (_, _) {});
    final homeResult = container.read(home.future);
    final detailsResult = container.read(details.future);
    await startingZip.future.timeout(const Duration(seconds: 2));
    finishZip.complete();
    expect(await homeResult, (logoUrl: _logo, bannerUrl: null));
    expect(await detailsResult, (logoUrl: _logo, bannerUrl: _banner));
    homeState.close();
    detailsState.close();
    await container.pump();
    final next = container.listen(home, (_, _) {});
    expect(await container.read(home.future), (logoUrl: _logo, bannerUrl: null));
    next.close();
    expect(
      sources.calls.map((r) => r.uri.host),
      unorderedEquals(['api.ani.zip', 'graphql.anilist.co']),
    );
    final graph = sources.calls.singleWhere(
      (r) => r.uri.host == 'graphql.anilist.co',
    );
    expect(graph.data['variables'], {'id': 97940, 'malId': 34572});
    final zip = sources.calls.singleWhere((r) => r.uri.host == 'api.ani.zip');
    expect(zip.queryParameters, {'mal_id': 34572});
  });

  test('AniList-only work uses the AniZip AniList ID and best wide fallback', () async {
    final sources = _Sources((request) => (
      status: 200,
      data: request.uri.host == 'api.ani.zip'
          ? _zip()
          : _aniList(id: 420, banner: _banner), // reject a mismatched result
    ));
    final request = animeHeroArtworkRequest(
      _item(ids: const {'aniListId': '97940'}, banner: _poster),
      includeBanner: true,
    );
    expect(
      await sources.service.heroArtworkFor(request),
      (logoUrl: _logo, bannerUrl: _fanart),
    );
    final zip = sources.calls.singleWhere((r) => r.uri.host == 'api.ani.zip');
    expect(zip.queryParameters, {'anilist_id': 97940});
  });

  test('a known mapping miss tries the other explicit ID; mismatches are ignored', () async {
    final sources = _Sources((request) {
      if (request.queryParameters.containsKey('mal_id')) {
        return (status: 404, data: null);
      }
      return (status: 200, data: _zip(mal: 9999));
    });
    final request = animeHeroArtworkRequest(_item());
    final service = sources.service;
    expect(await service.heroArtworkFor(request), (logoUrl: null, bannerUrl: null));
    expect(await service.heroArtworkFor(request), (logoUrl: null, bannerUrl: null));
    expect(sources.calls.map((r) => r.queryParameters), [
      {'mal_id': 34572},
      {'anilist_id': 97940},
    ]);
  });

  test('a temporary source failure can recover on next visit', () async {
    var count = 0;
    final sources = _Sources((_) {
      count++;
      if (count == 1) return (status: 503, data: null);
      return (status: 200, data: _zip());
    });
    final request = animeHeroArtworkRequest(_item());
    final service = sources.service;
    expect(await service.heroArtworkFor(request), (logoUrl: null, bannerUrl: null));
    expect(await service.heroArtworkFor(request), (logoUrl: _logo, bannerUrl: null));
    expect(await service.heroArtworkFor(request), (logoUrl: _logo, bannerUrl: null));
    expect(sources.calls, hasLength(2));
  });

  test('a catalogue poster is not a logo or a wide image', () async {
    final sources = _Sources((request) {
      if (request.uri.host == 'api.ani.zip') {
        return (
          status: 200,
          data: {
            'images': [
              {'coverType': 'Poster', 'url': _poster},
              {'coverType': 'ClearLogo', 'url': null},
              {'coverType': 'Fanart', 'url': 'not-a-url'},
            ],
          },
        );
      }
      return (status: 200, data: _aniList());
    });
    final request = animeHeroArtworkRequest(
      _item(ids: const {'mal_id': '34572'}),
      includeBanner: true,
    );
    final service = sources.service;
    expect(await service.heroArtworkFor(request), (logoUrl: null, bannerUrl: null));
    expect(await service.heroArtworkFor(request), (logoUrl: null, bannerUrl: null));
    expect(sources.calls, hasLength(2));
  });
}
