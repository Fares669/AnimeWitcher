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

const _poster = 'https://fixture.invalid/title-cached-art.png';

class _FixturePaths extends PathProviderPlatform {
  _FixturePaths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

// Exercise the real service on both source revisions while counting the reads
// that the real poster widget would have normalized and looked up separately.
class _ArtworkReads implements ArtworkFallbackService {
  _ArtworkReads(this.source);
  final ArtworkFallbackService source;
  int reads = 0;
  final fetches = <String>[];

  @override
  bool hasResolvedTitle(String title) {
    reads++;
    return source.hasResolvedTitle(title);
  }

  @override
  String? cachedForTitle(String title) {
    reads++;
    return source.cachedForTitle(title);
  }

  @override
  String? cachedTitleResolution(String title) {
    reads++;
    // The old comparison uses the two methods above, before this API exists.
    return (source as dynamic).cachedTitleResolution(title) as String?;
  }

  @override
  Future<String?> posterForTitle(String title) {
    fetches.add(title);
    return source.posterForTitle(title);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('one title cache read per mounted fallback poster', (
    tester,
  ) async {
    const stock = bool.fromEnvironment('STOCK_TITLE_CACHE_READ');
    final oldPaths = PathProviderPlatform.instance;
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('aw-title-fallback'),
    ))!;
    PathProviderPlatform.instance = _FixturePaths(directory.path);
    addTearDown(() async {
      PathProviderPlatform.instance = oldPaths;
      await directory.delete(recursive: true);
    });
    final titles = [
      for (var i = 0; i < 16; i++) 'Mixed Positive Ω عربي $i',
      for (var i = 0; i < 8; i++) 'Mixed Missing Ω عربي $i',
      'Mixed Cold Ω عربي',
    ];
    final requests = <List<String>>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expectSync(options.uri.host, 'graphql.anilist.co');
            final vars = (options.data as Map)['variables'] as Map;
            requests.add(vars.values.cast<String>().toList());
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': {
                    for (final entry in vars.entries)
                      entry.key: {
                        'media': [
                          if ((entry.value as String).contains('Positive'))
                            {
                              'coverImage': {'large': _poster},
                            },
                        ],
                      },
                  },
                },
              ),
            );
          },
        ),
      );
    final initialPolicy = artworkFallbackEnabled.value;
    applyArtworkFallbackEnabled(true);
    final imageCache = PaintingBinding.instance.imageCache;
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
    final prepared = [
      for (final title in titles.take(24)) actual.posterForTitle('  $title  '),
    ];
    await tester.pump(const Duration(milliseconds: 104));
    expect(await Future.wait(prepared), [
      for (var i = 0; i < 16; i++) _poster,
      for (var i = 0; i < 8; i++) null,
    ]);
    expect(requests.expand((batch) => batch), titles.take(24));
    requests.clear();
    final provider = CachedNetworkImageProvider(
      _poster,
      cacheManager: posterCacheManager,
    );
    final key = await provider.obtainKey(ImageConfiguration.empty);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.teal, ui.BlendMode.src);
    final picture = recorder.endRecording();
    final frame = picture.toImageSync(2, 3);
    picture.dispose();
    imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: frame)),
      ),
    );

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
                    for (final title in [...titles, '   '])
                      SizedBox(
                        width: 44,
                        height: 45,
                        child: FallbackPosterImage(
                          imageUrl: '',
                          malId: null,
                          title: ' ${title.toUpperCase()} ',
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
    final firstReads = service.reads;
    expect(firstReads, stock ? 49 : 25);
    expect(find.byType(CachedNetworkImage), findsNWidgets(16));
    expect(find.text('no art'), findsNWidgets(10));
    final first = await digest();
    await tester.pump(const Duration(milliseconds: 70));
    expect(service.fetches, [titles.last.toUpperCase()]);
    expect(requests, [
      [titles.last.toUpperCase()],
    ]);
    await mount(2);
    final secondReads = service.reads - firstReads;
    expect(secondReads, stock ? 50 : 25);
    expect(service.fetches, hasLength(1));
    expect(find.byType(CachedNetworkImage), findsNWidgets(16));
    expect(find.text('no art'), findsNWidgets(10));
    expect(await digest(), first);
    await tester.pump(const Duration(seconds: 6));
    final stored = storage.settings['artwork_fallback_posters_json'];
    expect(stored, {
      't:${titles.first.toLowerCase()}': _poster,
      for (final title in titles.skip(1).take(15))
        't:${title.toLowerCase()}': _poster,
    });
    expect(actual.hasResolvedTitle(titles[16]), isTrue);
    expect(actual.cachedForTitle(titles[16]), isNull);
    expect(await actual.posterForTitle(titles[16]), isNull);
    expect(requests, hasLength(1));
    expect(tester.takeException(), isNull);
    debugPrint('ARTWORK04_WORK first=$firstReads second=$secondReads');
    debugPrint('ARTWORK04_PIXELS $first');
  });
}
