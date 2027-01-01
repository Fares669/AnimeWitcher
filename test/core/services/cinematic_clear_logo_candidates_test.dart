import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/animap_service.dart';
import 'package:animewitcher/core/services/anime_clear_logo_candidates.dart';
import 'package:animewitcher/core/services/anime_logo_settings.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/external_clear_logo_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _mal = 34572;
const _ani = 97940;
const _tmdb = 73223;
const _tvdb = 331753;
const _tmdbLogo = 'https://image.tmdb.org/t/p/w500/cold-fixture.png';
const _cinemetaLogo = 'https://images.metahub.space/logo/medium/tt7441658/img';
const _config = AnimeLogoSettings(
  tmdbCredential: 'fixture.read.token',
  tvdbApiKey: 'fixture-key',
);

class _Settings extends AnimeLogoSettingsController {
  _Settings(this.initial);

  final AnimeLogoSettings initial;

  @override
  Future<AnimeLogoSettings> build() async => initial;

  void replace(AnimeLogoSettings next) => state = AsyncData(next);
}

MultimediaItem _item({
  int mal = _mal,
  int ani = _ani,
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Fixture',
  url: 'https://animewitcher.com/watch/fixture',
  posterUrl: '',
  provider: animeWitcherNativeProviderId,
  contentType: type,
  nativeCatalogueIds: (malId: mal, aniListId: ani, hasAmbiguousIds: false),
);

class _Fixture {
  _Fixture({
    required this.container,
    required this.settings,
    required this.maps,
    required this.release,
    required this.entered,
    required this.requests,
  });

  final ProviderContainer container;
  final _Settings settings;
  final AniMapService maps;
  final Completer<void> release;
  final Completer<void> entered;
  final List<String> requests;
}

Future<_Fixture> _fixture() async {
  final dir = await Directory.systemTemp.createTemp('aw-logo-candidates-');
  addTearDown(() => dir.delete(recursive: true));
  final release = Completer<void>();
  final entered = Completer<void>();
  final mapDio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          entered.complete();
          await release.future;
          handler.resolve(
            Response<ResponseBody>(
              requestOptions: request,
              statusCode: 200,
              data: ResponseBody.fromString(
                jsonEncode([
                  for (final offset in [0, 1])
                    {
                      'mal_id': _mal + offset,
                      'anilist_id': [_ani + offset],
                      'tmdb_id': [
                        {'type': 'tv', 'id': _tmdb},
                      ],
                      'tvdb_id': [_tvdb],
                    },
                  {
                    'mal_id': _mal + 2,
                    'anilist_id': [_ani + 2],
                    'tmdb_id': [
                      {'type': 'movie', 'id': 42},
                    ],
                    'tvdb_id': [47],
                  },
                ]),
                200,
              ),
            ),
          );
        },
      ),
    );
  addTearDown(() => mapDio.close(force: true));
  final maps = AniMapService(
    dio: mapDio,
    directory: () async => dir,
    minimumRows: 1,
  );
  final requests = <String>[];
  final logoDio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request.uri.path);
          expect(request.uri.host, 'api.themoviedb.org');
          expect(request.uri.path, '/3/tv/$_tmdb/images');
          expect(request.headers['Authorization'], 'Bearer fixture.read.token');
          handler.resolve(
            Response<Object>(
              requestOptions: request,
              statusCode: 200,
              data: {
                'id': _tmdb,
                'logos': [
                  {'file_path': '/cold-fixture.png', 'iso_639_1': 'ar'},
                ],
              },
            ),
          );
        },
      ),
    );
  final client = ExternalClearLogoService(dio: logoDio);
  addTearDown(client.dispose);
  final settings = _Settings(_config);
  final container = ProviderContainer(
    overrides: [
      aniMapServiceProvider.overrideWithValue(maps),
      externalClearLogoServiceProvider.overrideWithValue(client),
      animeLogoSettingsProvider.overrideWith(() => settings),
      animeHeroArtworkProvider.overrideWith(
        (_, _) => (logoUrl: _cinemetaLogo, bannerUrl: null),
      ),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(() async {
    if (!release.isCompleted) release.complete();
    await maps.refreshOnLaunch();
  });
  await container.read(animeLogoSettingsProvider.future);
  return _Fixture(
    container: container,
    settings: settings,
    maps: maps,
    release: release,
    entered: entered,
    requests: requests,
  );
}

void main() {
  test(
    'cold logo lookup honors priority without blocking ordinary lookup',
    () async {
      final fixture = await _fixture();
      final work = animeClearLogoWork(_item(mal: _mal + 1, ani: _ani + 1));
      final provider = animeClearLogoSessionProvider(work);
      final subscription = fixture.container.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      final refresh = fixture.maps.refreshOnLaunch();
      await fixture.entered.future;
      final session = fixture.container.read(provider);
      final pending = session.candidates(AnimeLogoSource.tmdb);
      expect(
        await fixture.maps.lookup(malId: _mal + 1, aniListId: _ani + 1),
        isNull,
      );
      expect(fixture.requests, isEmpty);
      fixture.release.complete();
      expect(await pending, [_tmdbLogo]);
      await refresh;
      expect(await session.candidates(AnimeLogoSource.tmdb), [_tmdbLogo]);
      expect(fixture.requests, ['/3/tv/$_tmdb/images']);
    },
  );

  test(
    'clearing a credential prevents dispatch from an old pending session',
    () async {
      final fixture = await _fixture();
      final provider = animeClearLogoSessionProvider(
        animeClearLogoWork(_item()),
      );
      final subscription = fixture.container.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      final refresh = fixture.maps.refreshOnLaunch();
      await fixture.entered.future;
      final stale = fixture.container
          .read(provider)
          .candidates(AnimeLogoSource.tmdb);
      fixture.settings.replace(const AnimeLogoSettings());
      fixture.release.complete();
      expect(await stale, isEmpty);
      await refresh;
      final plan = fixture.container.read(animeClearLogoPlanProvider);
      expect(plan.sources, [AnimeLogoSource.cinemeta]);
      final session = fixture.container.read(provider);
      expect(await session.candidates(AnimeLogoSource.tmdb), isEmpty);
      expect(await session.candidates(AnimeLogoSource.cinemeta), [
        _cinemetaLogo,
      ]);
      expect(fixture.requests, isEmpty);
    },
  );

  test(
    'contradictory typed identity never guesses an external endpoint',
    () async {
      final fixture = await _fixture();
      fixture.release.complete();
      await fixture.maps.refreshOnLaunch();
      final provider = animeClearLogoSessionProvider(
        animeClearLogoWork(
          _item(
            mal: _mal + 2,
            ani: _ani + 2,
            type: MultimediaContentType.series,
          ),
        ),
      );
      final subscription = fixture.container.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      final session = fixture.container.read(provider);
      expect(await session.candidates(AnimeLogoSource.tmdb), isEmpty);
      expect(await session.candidates(AnimeLogoSource.tvdb), isEmpty);
      expect(await session.candidates(AnimeLogoSource.cinemeta), [
        _cinemetaLogo,
      ]);
      expect(fixture.requests, isEmpty);
    },
  );
}
