import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture, debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/memory_storage_service.dart';

const _poster = 'https://fixture.invalid/id-cache-poster.png';
const _banner = 'https://fixture.invalid/id-cache-banner.png';
const _title = 'Warm Artwork Lookup';
const _firstId = 98280620;

class _FixturePaths extends PathProviderPlatform {
  _FixturePaths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

// Always use the real resolution service for storage, requests and answers.
// Count its entry points as called by the same production card on both sides.
class _ArtworkReads implements ArtworkFallbackService {
  _ArtworkReads(this.source);
  final ArtworkFallbackService source;
  int idReads = 0;
  final titleReads = <String>[];
  final fetches = <(int, bool)>[];

  @override
  bool hasResolved(int malId) {
    idReads++;
    return source.hasResolved(malId);
  }

  @override
  bool hasResolvedBanner(int malId) {
    idReads++;
    return source.hasResolvedBanner(malId);
  }

  @override
  String? cached(int malId) {
    idReads++;
    return source.cached(malId);
  }

  @override
  String? cachedBanner(int malId) {
    idReads++;
    return source.cachedBanner(malId);
  }

  // This method is only invoked by the candidate. Keep the same fixture on
  // stock, where the older service interface doesn't have the method yet.
  String? cachedAnimeResolution(int malId, {required bool preferBanner}) {
    idReads++;
    return (source as dynamic).cachedAnimeResolution(
      malId,
      preferBanner: preferBanner,
    ) as String?;
  }

  @override
  String? cachedTitleResolution(String title) {
    titleReads.add(title);
    return source.cachedTitleResolution(title);
  }

  @override
  Future<String?> posterFor(int malId) {
    fetches.add((malId, false));
    return source.posterFor(malId);
  }

  @override
  Future<String?> bannerFor(int malId) {
    fetches.add((malId, true));
    return source.bannerFor(malId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _putImage(String url, Color color) async {
  final provider = CachedNetworkImageProvider(
    url,
    cacheManager: posterCacheManager,
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(2, 3);
  picture.dispose();
  PaintingBinding.instance.imageCache.putIfAbsent(
    key,
    () => OneFrameImageStreamCompleter(
      SynchronousFuture(ImageInfo(image: image)),
    ),
  );
}

void main() {
  testWidgets('known anime covers and banners adopt one cached answer', (
    tester,
  ) async {
    const stock = bool.fromEnvironment('STOCK_ANIME_CACHE_READ');
    final oldPaths = PathProviderPlatform.instance;
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('aw-anime-fallback'),
    ))!;
    PathProviderPlatform.instance = _FixturePaths(directory.path);
    addTearDown(() async {
      PathProviderPlatform.instance = oldPaths;
      await directory.delete(recursive: true);
    });

    final requests = <(String, Object?)>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final host = options.uri.host;
            late final Map<String, dynamic> data;
            if (host == 'graphql.anilist.co') {
              final vars = (options.data as Map)['variables'] as Map;
              final ids = vars['ids'] as List<int>?;
              requests.add((host, ids ?? vars.values.toList()));
              data = {
                'data': ids == null
                    ? {
                        't0': {
                          'media': [
                            {
                              'coverImage': {'large': _poster},
                            },
                          ],
                        },
                      }
                    : {
                        'Page': {
                          'media': [
                            for (final id in ids)
                              if (id < _firstId + 16)
                                {
                                  'idMal': id,
                                  'bannerImage': _banner,
                                  'coverImage': {'large': _poster},
                                },
                          ],
                        },
                      },
              };
            } else if (host == 'api.ani.zip') {
              requests.add((host, options.queryParameters['mal_id']));
              data = <String, dynamic>{};
            } else {
              throw StateError('Unexpected request: ${options.uri}');
            }
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: data,
              ),
            );
          },
        ),
      );
    final initialPolicy = artworkFallbackEnabled.value;
    final imageCache = PaintingBinding.instance.imageCache;
    applyArtworkFallbackEnabled(true);
    addTearDown(() {
      applyArtworkFallbackEnabled(initialPolicy);
      imageCache
        ..clear()
        ..clearLiveImages();
      dio.close(force: true);
    });
    final storage = MemoryStorageService();
    final actual = ArtworkFallbackService(dio, storage);
    final service = _ArtworkReads(actual);
    final seeded = [
      for (var i = 0; i < 24; i++)
        i.isEven
            ? actual.posterFor(_firstId + i)
            : actual.bannerFor(_firstId + i),
      actual.posterForTitle(_title),
    ];
    await tester.pump(const Duration(milliseconds: 104));
    expect(await Future.wait(seeded), [
      for (var i = 0; i < 16; i++) i.isEven ? _poster : _banner,
      for (var i = 0; i < 8; i++) null,
      _poster,
    ]);
    requests.clear();
    await _putImage(_poster, Colors.teal);
    await _putImage(_banner, Colors.indigo);
    final viewport = GlobalKey();

    Future<void> mount(int visit) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: viewport,
          child: ProviderScope(
            overrides: [
              artworkFallbackServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Wrap(
                  key: ValueKey(visit),
                  textDirection: TextDirection.rtl,
                  children: [
                    for (var i = 0; i < 26; i++)
                      SizedBox(
                        width: 44,
                        height: 45,
                        child: FallbackPosterImage(
                          imageUrl: '',
                          malId: _firstId + i,
                          // 16 is a known id miss: must not show the cached
                          // title's art. 25 is unresolved: may use the title.
                          title: i == 16 || i == 25 ? _title : null,
                          preferBanner: i < 24 && i.isOdd,
                          fadeInDuration: Duration.zero,
                          placeholder: (_) => const SizedBox.expand(),
                          errorWidget: (_) => const Text('no art'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<String> digest() async {
      final render =
          viewport.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final screenshot = await render.toImage();
        try {
          return sha256
              .convert(Uint8List.sublistView((await screenshot.toByteData())!))
              .toString();
        } finally {
          screenshot.dispose();
        }
      }))!;
    }

    await mount(1);
    final firstReads = service.idReads;
    expect(firstReads, stock ? 50 : 26);
    expect(find.byType(CachedNetworkImage), findsNWidgets(17));
    expect(find.text('no art'), findsNWidgets(9));
    final first = await digest();
    await tester.pump(const Duration(milliseconds: 70));
    expect(service.fetches, [(_firstId + 24, false)]);
    expect(requests.map((request) => request.$1), [
      'graphql.anilist.co',
      'api.ani.zip',
    ]);
    expect(requests.first.$2, [_firstId + 24]);
    expect(requests.last.$2, _firstId + 24);
    await mount(2);
    final secondReads = service.idReads - firstReads;
    expect(secondReads, stock ? 51 : 26);
    expect(service.fetches, hasLength(1));
    expect(service.titleReads, [_title, _title]);
    expect(find.byType(CachedNetworkImage), findsNWidgets(17));
    expect(find.text('no art'), findsNWidgets(9));
    expect(await digest(), first);
    expect(actual.hasResolved(_firstId + 16), isTrue);
    expect(actual.hasResolvedBanner(_firstId + 17), isTrue);
    expect(actual.cached(_firstId + 16), isNull);
    expect(actual.cachedBanner(_firstId + 17), isNull);
    expect(await actual.posterFor(_firstId + 16), isNull);
    expect(await actual.bannerFor(_firstId + 17), isNull);
    expect(requests, hasLength(2));
    await tester.pump(const Duration(seconds: 6));
    expect(storage.settings['artwork_fallback_posters_json'], {
      for (var i = 0; i < 16; i += 2) '${_firstId + i}': _poster,
      't:${_title.toLowerCase()}': _poster,
    });
    expect(tester.takeException(), isNull);
    debugPrint(
      'ARTWORK_CACHE_ADOPTION_WORK first=$firstReads second=$secondReads',
    );
    debugPrint('ARTWORK_CACHE_ADOPTION_PIXELS $first');
  });
}
