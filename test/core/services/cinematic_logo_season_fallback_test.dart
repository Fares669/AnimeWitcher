import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/services/animap_service.dart';
import 'package:animewitcher/core/services/anime_clear_logo_candidates.dart';
import 'package:animewitcher/core/services/anime_hero_artwork.dart';
import 'package:animewitcher/core/services/anime_logo_season_fallback.dart';
import 'package:animewitcher/core/services/anime_logo_settings.dart';
import 'package:animewitcher/core/services/external_clear_logo_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

const _logo = 'https://images.metahub.space/logo/medium/tt9335498/img';
const _tmdbLogo = 'https://image.tmdb.org/t/p/w500/logo-ar.png';
const _tvdbLogo =
    'https://artworks.thetvdb.com/banners/v4/series/348545/clearlogo/a.png';
const _base = (mal: 38000, ani: 101922, title: 'Kimetsu no Yaiba');
const _train = (
  mal: 49926,
  ani: 129874,
  title: 'Kimetsu no Yaiba: Mugen Ressha-hen (TV)',
);
const _district = (
  mal: 47778,
  ani: 142329,
  title: 'Kimetsu no Yaiba: Yuukaku-hen',
);
const _village = (
  mal: 51019,
  ani: 145139,
  title: 'Kimetsu no Yaiba: Katanakaji no Sato-hen',
);
const _hashira = (
  mal: 55701,
  ani: 166240,
  title: 'Kimetsu no Yaiba: Hashira Geiko-hen',
);
const _film = (
  mal: 40456,
  ani: 112151,
  title: 'Kimetsu no Yaiba: Mugen Ressha-hen',
);
typedef _Ids = ({int mal, int ani, String title});

Map<String, Object> _media(_Ids ids, {String format = 'TV'}) => {
  'id': ids.ani,
  'idMal': ids.mal,
  'type': 'ANIME',
  'format': format,
  'title': {'romaji': ids.title},
};

Map<String, Object> _edge(
  _Ids ids, {
  String relation = 'PREQUEL',
  String format = 'TV',
}) => {'relationType': relation, 'node': _media(ids, format: format)};

Map<String, Object> _graph(
  _Ids ids,
  List<Map<String, Object>> edges, {
  String format = 'TV',
}) => {
  'data': {
    'Media': {
      ..._media(ids, format: format),
      'relations': {'edges': edges},
    },
  },
};

Map<String, Object> _row(
  _Ids ids, {
  int? tmdb,
  int? tvdb,
  String? imdb,
  bool movie = false,
}) => {
  'mal_id': ids.mal,
  'anilist_id': [ids.ani],
  'tmdb_id': [
    if (tmdb != null) {'id': tmdb, 'type': movie ? 'movie' : 'tv'},
  ],
  'tvdb_id': [if (tvdb != null) tvdb],
  'imdb_id': [if (imdb != null) imdb],
};

MultimediaItem _item(
  _Ids ids, {
  MultimediaContentType type = MultimediaContentType.series,
}) => MultimediaItem(
  title: ids.title,
  url: 'https://animewitcher.com/watch/${ids.mal}',
  posterUrl: 'https://example.test/poster.jpg',
  bannerUrl: 'https://example.test/native-banner.jpg',
  provider: animeWitcherNativeProviderId,
  contentType: type,
  nativeCatalogueIds: (
    malId: ids.mal,
    aniListId: ids.ani,
    hasAmbiguousIds: false,
  ),
);

const _settings = AnimeLogoSettings(
  order: [AnimeLogoSource.tvdb, AnimeLogoSource.tmdb, AnimeLogoSource.cinemeta],
  tmdbCredential: 'fixture.read.token',
  tvdbApiKey: 'fixture-key',
);

class _Settings extends AnimeLogoSettingsController {
  @override
  Future<AnimeLogoSettings> build() async => _settings;

  void replace(AnimeLogoSettings next) => state = AsyncData(next);
}

Future<
  ({
    ProviderContainer container,
    AniMapService maps,
    _Settings settings,
    List<int> graphReads,
    List<String> apiReads,
  })
>
_fixture({
  List<Map<String, Object>> extraRows = const [],
  Map<int, Map<String, Object>> extraGraph = const {},
  Completer<void>? graphWait,
}) async {
  final dir = await Directory.systemTemp.createTemp('aw-series-logo');
  addTearDown(() => dir.delete(recursive: true));
  final rows = [
    _row(_base, tmdb: 85937, tvdb: 348545, imdb: 'tt9335498'),
    for (final ids in [_train, _district, _village, _hashira]) _row(ids),
    // A movie has its own legitimate artwork. It must never win the TV walk.
    _row(_film, tmdb: 635302, tvdb: 12345, imdb: 'tt11032374', movie: true),
    ...extraRows,
  ];
  final mapDio = Dio()
    ..httpClientAdapter = FirestoreWireAdapter((request) {
      expect(request.uri.host, 'animap.id');
      return ResponseBody.fromString(
        jsonEncode(rows),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });
  addTearDown(mapDio.close);
  final maps = AniMapService(
    dio: mapDio,
    directory: () async => dir,
    minimumRows: 1,
  );
  await maps.refreshOnLaunch();

  final graphReads = <int>[];
  final graphs = {
    _hashira.ani: _graph(_hashira, [_edge(_village)]),
    _village.ani: _graph(_village, [_edge(_district)]),
    _district.ani: _graph(_district, [
      _edge(_film, format: 'MOVIE'),
      _edge(_train),
    ]),
    _train.ani: _graph(_train, [
      _edge(_base),
      _edge(_film, relation: 'ALTERNATIVE', format: 'MOVIE'),
    ]),
    ...extraGraph,
  };
  final graphDio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          expect(request.uri.host, 'graphql.anilist.co');
          final variables = (request.data as Map)['variables'] as Map;
          final ani = variables['id'] as int;
          graphReads.add(ani);
          if (graphWait != null) await graphWait.future;
          final answer = graphs[ani];
          expect(
            answer,
            isNotNull,
            reason: 'do not fetch unneeded or non-season graph nodes',
          );
          handler.resolve(
            Response<Object?>(
              requestOptions: request,
              statusCode: 200,
              data: answer,
            ),
          );
        },
      ),
    );
  addTearDown(() => graphDio.close(force: true));
  if (graphWait != null) {
    addTearDown(() {
      if (!graphWait.isCompleted) graphWait.complete();
    });
  }

  final apiReads = <String>[];
  final external = ExternalClearLogoService(
    dio: Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            apiReads.add(request.uri.path);
            final Object data = switch (request.uri.path) {
              '/v4/login' => {
                'status': 'success',
                'data': {'token': 'fixture-token'},
              },
              '/v4/artwork/types' => {
                'status': 'success',
                'data': [
                  {'id': 23, 'name': 'ClearLogo', 'recordType': 'series'},
                ],
              },
              '/v4/series/348545/artworks' => {
                'status': 'success',
                'data': {
                  'id': 348545,
                  'artworks': [
                    {'type': 23, 'image': _tvdbLogo, 'language': 'ara'},
                  ],
                },
              },
              '/3/tv/85937/images' => {
                'id': 85937,
                'logos': [
                  {'file_path': '/logo-en.png', 'iso_639_1': 'en'},
                  {'file_path': '/logo-ar.png', 'iso_639_1': 'ar'},
                ],
              },
              _ => throw StateError(
                'Unexpected logo endpoint ${request.uri.path}',
              ),
            };
            handler.resolve(
              Response<Object?>(
                requestOptions: request,
                statusCode: 200,
                data: data,
              ),
            );
          },
        ),
      ),
  );
  addTearDown(external.dispose);
  final settings = _Settings();
  final container = ProviderContainer(
    overrides: [
      aniMapServiceProvider.overrideWithValue(maps),
      dioClientProvider.overrideWithValue(graphDio),
      externalClearLogoServiceProvider.overrideWithValue(external),
      animeLogoSettingsProvider.overrideWith(() => settings),
    ],
  );
  addTearDown(container.dispose);
  await container.read(animeLogoSettingsProvider.future);
  return (
    container: container,
    maps: maps,
    settings: settings,
    graphReads: graphReads,
    apiReads: apiReads,
  );
}

void main() {
  test('real later-season ID gap: all three providers share a bounded TV walk, never playback aliases', () async {
    final f = await _fixture();
    final work = animeClearLogoWork(_item(_hashira));
    final provider = animeClearLogoSessionProvider(work);
    final sub = f.container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    expect(f.container.read(animeClearLogoPlanProvider).sources, [
      AnimeLogoSource.tvdb,
      AnimeLogoSource.tmdb,
      AnimeLogoSource.cinemeta,
    ]);
    final session = f.container.read(provider);
    expect(await session.candidates(AnimeLogoSource.tvdb), [_tvdbLogo]);
    expect(f.apiReads, [
      '/v4/login',
      '/v4/artwork/types',
      '/v4/series/348545/artworks',
    ]);
    expect(await session.candidates(AnimeLogoSource.tmdb), [
      _tmdbLogo,
      'https://image.tmdb.org/t/p/w500/logo-en.png',
    ]);
    expect(await session.candidates(AnimeLogoSource.cinemeta), [_logo]);
    expect(f.graphReads, [
      _hashira.ani,
      _village.ani,
      _district.ani,
      _train.ani,
    ]);
    expect(f.apiReads.last, '/3/tv/85937/images');
    expect(await f.maps.resolveImdbId(malId: _hashira.mal), isNull);
    final exact = await f.maps.lookup(
      malId: _hashira.mal,
      aniListId: _hashira.ani,
    );
    expect(exact!.tmdb, isEmpty);
    expect(exact.tvdbIds, isEmpty);
    expect(
      await f.maps.resolveLogoImdbId(malId: _hashira.mal),
      isNull,
      reason: 'lookup contract remains exact; shared art is not a playback ID',
    );

    final direct = animeHeroArtworkProvider(
      animeHeroArtworkRequest(_item(_base), includeBanner: true),
    );
    final directSub = f.container.listen(direct, (_, _) {});
    addTearDown(directSub.close);
    expect(await f.container.read(direct.future), (
      logoUrl: _logo,
      bannerUrl: 'https://example.test/native-banner.jpg',
    ));
    expect(
      f.graphReads,
      hasLength(4),
      reason: 'exact match stays entirely local',
    );
  });

  test('an AniList-only sequel with no AniMap row can still use its verified ancestor', () async {
    const missing = (
      mal: 75999,
      ani: 199999,
      title: 'Kimetsu no Yaiba: Part 5',
    );
    final f = await _fixture(
      extraGraph: {
        missing.ani: _graph(missing, [_edge(_hashira)]),
      },
    );
    final item = MultimediaItem(
      title: missing.title,
      url: 'https://animewitcher.com/watch/new',
      posterUrl: '',
      provider: animeWitcherNativeProviderId,
      contentType: MultimediaContentType.series,
      nativeCatalogueIds: (
        malId: null,
        aniListId: missing.ani,
        hasAmbiguousIds: false,
      ),
    );
    final provider = animeHeroArtworkProvider(animeHeroArtworkRequest(item));
    final sub = f.container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    expect((await f.container.read(provider.future)).logoUrl, _logo);
    expect(f.graphReads, [
      missing.ani,
      _hashira.ani,
      _village.ani,
      _district.ani,
      _train.ani,
    ]);
    expect(await f.maps.lookup(aniListId: missing.ani), isNull);
    expect(f.apiReads, isEmpty);
  });

  test('concurrent source interest coalesces, clearing credentials cannot revive a stale request', () async {
    final held = Completer<void>();
    final f = await _fixture(graphWait: held);
    final provider = animeClearLogoSessionProvider(
      animeClearLogoWork(_item(_hashira)),
    );
    final sub = f.container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    final session = f.container.read(provider);
    final tmdb = session.candidates(AnimeLogoSource.tmdb);
    final tvdb = session.candidates(AnimeLogoSource.tvdb);
    final logo = session.candidates(AnimeLogoSource.cinemeta);
    for (var i = 0; i < 100 && f.graphReads.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(f.graphReads, [_hashira.ani]);
    f.settings.replace(const AnimeLogoSettings());
    held.complete();
    expect(await tmdb, isEmpty);
    expect(await tvdb, isEmpty);
    // The CineMeta session may have been disposed on settings change.
    await logo;
    expect(f.apiReads, isEmpty);
    expect(f.graphReads.toSet().length, f.graphReads.length);
  });

  test('same-series artwork only: reject movie, side story, separately named sequel, ambiguous branch, contradictory IDs', () async {
    const movie = (mal: 75001, ani: 190001, title: 'Kimetsu no Yaiba: Part 5');
    const side = (mal: 75002, ani: 190002, title: 'Kimetsu no Yaiba: Part 5');
    const other = (mal: 75003, ani: 190003, title: 'Different named sequel');
    const ambiguous = (
      mal: 75004,
      ani: 190004,
      title: 'Kimetsu no Yaiba: Part 5',
    );
    const conflict = (
      mal: 75005,
      ani: 190005,
      title: 'Kimetsu no Yaiba: Part 5',
    );
    const separate = (
      mal: 75006,
      ani: 190006,
      title: 'Kimetsu no Yaiba: Part 5',
    );
    final f = await _fixture(
      extraRows: [
        for (final ids in [movie, side, other, ambiguous, conflict]) _row(ids),
        _row(separate, tmdb: 99876),
      ],
      extraGraph: {
        movie.ani: _graph(movie, [_edge(_base)], format: 'MOVIE'),
        side.ani: _graph(side, [_edge(_base, relation: 'SIDE_STORY')]),
        other.ani: _graph(other, [_edge(_base)]),
        ambiguous.ani: _graph(ambiguous, [_edge(_base), _edge(_train)]),
        // The graph must never be called with a contradictory MAL/AniList pair.
        separate.ani: _graph(separate, [_edge(_base)]),
      },
    );
    final resolver = f.container.read(animeLogoSeasonFallbackProvider);
    for (final ids in [movie, side, other, ambiguous]) {
      expect(
        await resolver.resolve(
          animeLogoSeasonRequest(animeHeroArtworkRequest(_item(ids))),
        ),
        isNull,
      );
    }
    expect(
      await resolver.resolve((
        malId: conflict.mal,
        aniListId: _base.ani,
        declaredImdb: null,
      )),
      isNull,
    );
    expect(f.graphReads, [movie.ani, side.ani, other.ani, ambiguous.ani]);

    final partial = await resolver.resolve(
      animeLogoSeasonRequest(animeHeroArtworkRequest(_item(separate))),
    );
    expect(partial?.tmdbTvId, 99876);
    expect(partial?.imdbId, isNull);
    expect(partial?.tvdbSeriesId, isNull);
    expect(f.graphReads.last, separate.ani);
  });
}
