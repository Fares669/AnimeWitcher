import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/characters/presentation/anime_characters_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/character_details_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_portrait_image.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/test_fonts.dart';

class _CachePaths extends PathProviderPlatform {
  _CachePaths(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

class _ObservedPortraitFile implements package_file.File {
  _ObservedPortraitFile(this.source);
  final package_file.File source;
  int bytesThroughDart = 0;

  @override
  String get path => source.path;

  @override
  package_file.FileSystem get fileSystem => source.fileSystem;

  @override
  Future<Uint8List> readAsBytes() async {
    final result = await source.readAsBytes();
    bytesThroughDart += result.length;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CastFiles extends BaseCacheManager {
  _CastFiles(this.portrait, this.refresh);
  final _ObservedPortraitFile portrait;
  final _ObservedPortraitFile refresh;
  final releaseRefresh = Completer<void>();
  final requests = <String>[];
  final progressRequests = <bool>[];
  int progressEvents = 0;

  Iterable<DownloadProgress> _progress(
    String url,
    int total,
    int chunks,
  ) sync* {
    for (var i = 1; i <= chunks; i++) {
      progressEvents++;
      yield DownloadProgress(url, total, total * i ~/ (chunks + 1));
    }
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    requests.add(url);
    progressRequests.add(withProgress);
    final refreshable = url.endsWith('/0.png');
    final cold = url.endsWith('/5.png');
    if (withProgress && cold) {
      for (final event in _progress(url, portrait.source.lengthSync(), 4)) {
        yield event;
      }
    }
    yield FileInfo(
      portrait,
      cold ? FileSource.Online : FileSource.Cache,
      DateTime.utc(refreshable ? 2000 : 2045),
      url,
    );
    if (refreshable) {
      await releaseRefresh.future;
      if (withProgress) {
        for (final event in _progress(url, refresh.source.lengthSync(), 8)) {
          yield event;
        }
      }
      yield FileInfo(refresh, FileSource.Online, DateTime.utc(2045), url);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CastProvider extends AnimeWitcherNativeProvider {
  _CastProvider(this.cast) : super(Dio(), SettingsRepository(StorageService()));

  final List<Actor> cast;

  @override
  Future<List<Actor>> getAnimeCharacters(
    String animeId, {
    int limit = 50,
    String? role,
  }) async => cast;

  @override
  Future<AnimeWitcherCastPage> getAnimeCharacterPage(
    String animeId, {
    String? role,
    AnimeWitcherCastCursor? cursor,
    bool forceRefresh = false,
  }) async => AnimeWitcherCastPage(
    items: role == null
        ? await getAnimeCharacters(animeId)
        : await getAnimeCharactersByRole(animeId, role),
  );

  @override
  Future<AnimeWitcherCharacterDocument?> getCharacterDocument(String id) async {
    final actor = cast.firstWhere((actor) => actor.id == id);
    return AnimeWitcherCharacterDocument(
      id: id,
      name: actor.name,
      likes: actor.likes,
      imageUrl: actor.image,
    );
  }

  @override
  Future<List<AnimeWitcherCharacterShow>> getCharacterAnimes(
    AnimeWitcherCharacterDocument character,
  ) async => const [];
}

const _boundary = ValueKey<String>('casting-portrait-screen');
const _top = 0x9867baff;
const _bottom = 0x47a76bff;

Future<Uint8List> _png(int width, int height, {bool refreshed = false}) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(
      Color((refreshed ? _bottom : _top) >> 8 | 0xff000000),
      ui.BlendMode.src,
    )
    ..drawRect(
      Rect.fromLTRB(0, height / 2, width.toDouble(), height.toDouble()),
      Paint()..color = Color((refreshed ? _top : _bottom) >> 8 | 0xff000000),
    );
  final picture = recorder.endRecording();
  final frame = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = (await frame.toByteData(format: ui.ImageByteFormat.png))!;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    frame.dispose();
  }
}

Finder get _photos => find.byWidgetPredicate(
  (widget) => widget is RawImage && widget.image != null,
);

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var count = 0; count < 160 && !ready(); count++) {
    await tester.pump(const Duration(milliseconds: 40));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(ready(), isTrue);
  await tester.pumpAndSettle();
}

Future<(int, int)> _paintedColors(WidgetTester tester, Finder photo) async {
  final rect = tester.getRect(photo);
  final render = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  return (await tester.runAsync(() async {
    final screenshot = await render.toImage(pixelRatio: 2);
    try {
      final rgba = (await screenshot.toByteData())!;
      final x = (rect.center.dx * 2).round();
      int at(double relative) {
        final y = ((rect.top + rect.height * relative) * 2).round();
        return rgba.getUint32((y * screenshot.width + x) * 4);
      }

      return (at(0.28), at(0.65));
    } finally {
      screenshot.dispose();
    }
  }))!;
}

void main() {
  late Directory temp;
  late DefaultCacheManager manager;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('aw-character-cache-');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CachePaths(temp.path);
    try {
      manager = DefaultCacheManager();
      await manager.getFileFromCache('aw-character-cache-setup');
    } finally {
      PathProviderPlatform.instance = paths;
    }
  });
  tearDownAll(() => temp.delete(recursive: true));

  const stockFileLoad = bool.fromEnvironment('STOCK_CHARACTER_FILE_LOAD');
  const stockProgress = bool.fromEnvironment('STOCK_CHARACTER_PROGRESS');
  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    testWidgets(
      'real cast retains file decode size, refresh and navigation on ${platform.name}',
      (tester) async {
        const fs = LocalFileSystem();
        final initial = (await tester.runAsync(() async {
          final bytes = await _png(1200, 1800);
          return await fs
              .file('${temp.path}/owned-picture-stale.png')
              .writeAsBytes(bytes, flush: true);
        }))!;
        final refreshed = (await tester.runAsync(() async {
          final bytes = await _png(1200, 1800, refreshed: true);
          return await fs
              .file('${temp.path}/owned-picture-refresh.png')
              .writeAsBytes(bytes, flush: true);
        }))!;
        final files = _CastFiles(
          _ObservedPortraitFile(initial),
          _ObservedPortraitFile(refreshed),
        );
        final priorManager = CachedNetworkImageProvider.defaultCacheManager;
        final priorMode = highQualityArtwork.value;
        CachedNetworkImageProvider.defaultCacheManager = files;
        highQualityArtwork.value = true;
        final cache = PaintingBinding.instance.imageCache;
        cache
          ..clear()
          ..clearLiveImages();
        tester.view.physicalSize = const Size(2560, 1440);
        tester.view.devicePixelRatio = 2;
        addTearDown(() {
          tester.view.reset();
          highQualityArtwork.value = priorMode;
          CachedNetworkImageProvider.defaultCacheManager = priorManager;
          cache
            ..clear()
            ..clearLiveImages();
        });
        final actors = [
          for (var i = 0; i < 6; i++)
            Actor(
              id: '$i',
              name: 'Portrait $i',
              image: 'https://owned-character.fixture.invalid/$i.png',
              likes: 5,
            ),
        ];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(StorageService()),
              activeProviderProvider.overrideWithValue(_CastProvider(actors)),
            ],
            child: const RepaintBoundary(
              key: _boundary,
              child: MaterialApp(
                locale: Locale('ar'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: AnimeCharactersScreen(animeId: 'fixture'),
              ),
            ),
          ),
        );
        await _waitFor(
          tester,
          () => _photos.evaluate().length == actors.length,
        );
        final firstCard = find.widgetWithText(
          CharacterPosterCard,
          'Portrait 0',
        );
        final firstPhoto = find.descendant(of: firstCard, matching: _photos);
        final before = tester.widget<RawImage>(firstPhoto).image!;
        final beforeShape = (before.width, before.height);
        expect(beforeShape, (598, 896));
        final expectProgress =
            stockProgress ||
            stockFileLoad ||
            platform == TargetPlatform.windows;
        expect(
          files.progressRequests,
          List.filled(actors.length, expectProgress),
        );
        final coldProgress = files.progressEvents;
        expect(coldProgress, expectProgress ? 4 : 0);
        expect(await _paintedColors(tester, firstPhoto), (_top, _bottom));
        final initialReads = files.portrait.bytesThroughDart;
        final expectCopy = stockFileLoad || platform == TargetPlatform.windows;
        expect(initialReads, expectCopy ? 6 * initial.lengthSync() : 0);
        expect(
          files.requests,
          unorderedEquals(actors.map((actor) => actor.image)),
        );
        final render = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_boundary),
        );
        Future<String> digest() async => (await tester.runAsync(() async {
          final frame = await render.toImage();
          try {
            final rgba = (await frame.toByteData())!;
            return sha256.convert(rgba.buffer.asUint8List()).toString();
          } finally {
            frame.dispose();
          }
        }))!;

        final staleFrame = await digest();
        files.releaseRefresh.complete();
        // Poll the raw decoded image's pixels, not just a request being sent.
        for (var i = 0; i < 80; i++) {
          if (await _paintedColors(tester, firstPhoto) == (_bottom, _top)) {
            break;
          }
          await tester.pump(const Duration(milliseconds: 30));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        await tester.pumpAndSettle();
        expect(await _paintedColors(tester, firstPhoto), (_bottom, _top));
        final updated = tester.widget<RawImage>(firstPhoto).image!;
        expect((updated.width, updated.height), beforeShape);
        final freshRead = files.refresh.bytesThroughDart;
        expect(freshRead, expectCopy ? refreshed.lengthSync() : 0);
        final refreshProgress = files.progressEvents - coldProgress;
        expect(refreshProgress, expectProgress ? 8 : 0);
        debugPrint(
          'art-resume-02 ${platform.name}: progress_requests='
          '${files.progressRequests.where((value) => value).length} '
          'cold=$coldProgress refresh=$refreshProgress',
        );
        expect(files.requests, hasLength(actors.length));
        final freshFrame = await digest();
        debugPrint(
          'art0097 platform=${platform.name} first_bytes=$initialReads '
          'refresh_bytes=$freshRead frames=$staleFrame,$freshFrame',
        );

        // The shared hero must still show and keep the refreshed portrait.
        await tester.tap(firstCard);
        final character = find.byType(CharacterDetailsScreen);
        await _waitFor(
          tester,
          () => find
              .descendant(of: character, matching: _photos)
              .evaluate()
              .isNotEmpty,
        );
        expect(files.requests, hasLength(actors.length));
        expect(
          await _paintedColors(
            tester,
            find.descendant(of: character, matching: _photos),
          ),
          (_bottom, _top),
        );
        final heroFrame = await digest();
        debugPrint('art0097 hero=${platform.name}:$heroFrame');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        if (Platform.isLinux) {
          final maps = File('/proc/self/maps').readAsStringSync();
          expect(maps, isNot(contains('/owned-picture-stale.png')));
          expect(maps, isNot(contains('/owned-picture-refresh.png')));
        }
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  const viewports = [
    (
      label: 'phone',
      platform: TargetPlatform.android,
      physicalSize: Size(780, 1688),
      decode: (448, 672),
    ),
    (
      label: 'desktop',
      platform: TargetPlatform.linux,
      physicalSize: Size(2560, 1440),
      decode: (598, 896),
    ),
  ];
  for (final viewport in viewports) {
    testWidgets(
      'cast grid and real details hero share a bounded native decode on ${viewport.label}',
      (tester) async {
        final originalMode = highQualityArtwork.value;
        highQualityArtwork.value = true;
        tester.view.physicalSize = viewport.physicalSize;
        tester.view.devicePixelRatio = 2;
        final cache = PaintingBinding.instance.imageCache;
        void clear() => cache
          ..clear()
          ..clearLiveImages();
        clear();
        addTearDown(() {
          tester.view.reset();
          highQualityArtwork.value = originalMode;
          clear();
        });

        const dimension = (1200, 1800);
        final actors = [
          for (var i = 0; i < 12; i++)
            Actor(
              id: '$i',
              name: 'Person-$i',
              image:
                  'https://character.fixture.invalid/large-${viewport.label}-$i.png',
              likes: 5,
            ),
        ];
        await tester.runAsync(() async {
          final data = await _png(dimension.$1, dimension.$2);
          for (final actor in actors) {
            await manager.putFile(actor.image!, data, fileExtension: 'png');
          }
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(StorageService()),
              activeProviderProvider.overrideWithValue(_CastProvider(actors)),
            ],
            child: const RepaintBoundary(
              key: _boundary,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: AnimeCharactersScreen(animeId: 'fixture'),
              ),
            ),
          ),
        );
        await _waitFor(
          tester,
          () => _photos.evaluate().length == actors.length,
        );

        final card = find.widgetWithText(CharacterPosterCard, 'Person-0');
        final cardPhoto = find.descendant(of: card, matching: _photos);
        final cardSize = tester.widget<RawImage>(cardPhoto).image!;
        final gridBytes = cache.currentSizeBytes;
        final gridCount = cache.currentSize;
        debugPrint(
          'Cast grid: ${cardSize.width}x${cardSize.height}, '
          'cache=$gridBytes bytes, entries=$gridCount',
        );
        expect(await _paintedColors(tester, cardPhoto), (_top, _bottom));
        expect(find.text('5'), findsNWidgets(actors.length));
        await tester.tap(card);
        await _waitFor(
          tester,
          () => find
              .descendant(
                of: find.byType(CharacterDetailsScreen),
                matching: _photos,
              )
              .evaluate()
              .isNotEmpty,
        );

        final heroPhoto = find.descendant(
          of: find.byType(CharacterDetailsScreen),
          matching: _photos,
        );
        expect(tester.getSize(heroPhoto), const Size(168, 236));
        expect(await _paintedColors(tester, heroPhoto), (_top, _bottom));
        final heroSize = tester.widget<RawImage>(heroPhoto).image!;
        final fullKey = CachedNetworkImageProvider(actors.first.image!);
        debugPrint(
          'Character details: ${heroSize.width}x${heroSize.height}, '
          'cache=${cache.currentSizeBytes} bytes, entries=${cache.currentSize}',
        );
        expect(cache.currentSizeBytes, gridBytes);
        expect(cache.currentSize, gridCount);
        expect(gridCount, actors.length);

        expect((cardSize.width, cardSize.height), viewport.decode);
        expect((heroSize.width, heroSize.height), viewport.decode);
        expect(cache.statusForKey(fullKey).tracked, isFalse);
        expect(
          gridBytes,
          actors.length * viewport.decode.$1 * viewport.decode.$2 * 4,
        );

        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        navigator.pop();
        await tester.pumpAndSettle();
        expect(card, findsOneWidget);
        expect(cache.currentSizeBytes, gridBytes);
      },
      variant: TargetPlatformVariant.only(viewport.platform),
    );
  }

  testWidgets(
    'Details Characters warms the nearby mixed cast and keeps portrait quality and navigation',
    (tester) async {
      final originalMode = highQualityArtwork.value;
      highQualityArtwork.value = true;
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2;
      final cache = PaintingBinding.instance.imageCache;
      void clear() => cache
        ..clear()
        ..clearLiveImages();
      clear();
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value = originalMode;
        clear();
      });

      await tester.runAsync(TestFonts.loadWalkthroughFonts);
      final cast = [
        for (var i = 0; i < 11; i++)
          for (final (role, name) in [
            ('شخصية ثانوية', 'Supporting'),
            ('شخصية رئيسية', 'Main'),
          ])
            Actor(
              id: '$name-$i',
              name: '$name $i',
              role: role,
              image: 'https://character.fixture.invalid/details-$name-$i.png',
            ),
      ];
      await tester.runAsync(() async {
        final data = await _png(1200, 1800);
        for (final actor in cast) {
          await manager.putFile(actor.image!, data, fileExtension: 'png');
        }
      });

      final opened = <String>[];
      final more = <String>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(StorageService()),
            activeProviderProvider.overrideWithValue(_CastProvider(cast)),
          ],
          child: RepaintBoundary(
            key: _boundary,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ThemeData.dark().copyWith(
                textTheme: ThemeData.dark().textTheme.apply(
                  fontFamily: 'NotoSansArabic',
                ),
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => ListView(
                    children: [
                      DetailsExtraTabs(
                        similar: const AsyncData([]),
                        related: const AsyncData([]),
                        relatedHasMore: false,
                        cast: AsyncData(cast),
                        onTabBecameVisible: (_) {},
                        onAnimeTap: (_) {},
                        onCharacterTap: (actor) {
                          opened.add(actor.id!);
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => CharacterDetailsScreen(
                                characterId: actor.id!,
                                initialName: actor.name,
                                initialImageUrl: actor.image,
                              ),
                            ),
                          );
                        },
                        onShowMoreCharacters: more.add,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_photos, findsNothing);

      final charactersTab = find.text(animeWitcherCharactersTabLabel);
      await tester.tap(charactersTab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 400));

      final cards = find.byType(CharacterPosterCard, skipOffstage: false);
      final builtPhotos = find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
        skipOffstage: false,
      );
      await _waitFor(
        tester,
        () =>
            cards.evaluate().isNotEmpty &&
            cards.evaluate().length == builtPhotos.evaluate().length &&
            cache.pendingImageCount == 0,
      );
      expect(cards, findsNWidgets(12));
      expect(cache.currentSize, 12);
      expect(cache.liveImageCount, 12);
      expect(cache.currentSizeBytes, cache.currentSize * 448 * 672 * 4);
      debugPrint(
        'Details Characters initial: cards=${cards.evaluate().length} '
        'entries=${cache.currentSize} bytes=${cache.currentSizeBytes} '
        'live=${cache.liveImageCount}',
      );

      Finder card(String role, int index) =>
          find.byKey(ValueKey('details-character-$role-$index'));
      Finder photoFor(Finder card) =>
          find.descendant(of: card, matching: _photos);
      Finder rail(String role) =>
          find.byKey(ValueKey('details-character-rail-$role'));
      ScrollPosition railPosition(String role) => tester
          .state<ScrollableState>(
            find.descendant(of: rail(role), matching: find.byType(Scrollable)),
          )
          .position;

      final main0 = card('Main', 0);
      final main1 = card('Main', 1);
      final support0 = card('Supporting', 0);
      expect(tester.getRect(main0).right, tester.getRect(rail('Main')).right);
      expect(
        tester.getRect(main0).left,
        greaterThan(tester.getRect(main1).left),
      );
      expect(tester.getRect(main0).top, lessThan(tester.getRect(support0).top));
      expect(tester.getSize(main0), const Size(110, 198));
      expect(railPosition('Main').pixels, 0);
      expect(railPosition('Supporting').pixels, 0);

      final firstPhoto = photoFor(main0);
      expect(await _paintedColors(tester, firstPhoto), (_top, _bottom));
      expect(await _paintedColors(tester, photoFor(support0)), (_top, _bottom));
      final firstImage = tester.widget<RawImage>(firstPhoto).image!;
      expect((firstImage.width, firstImage.height), (448, 672));

      final focus = tester
          .widget<Focus>(
            find
                .descendant(
                  of: find.descendant(
                    of: main0,
                    matching: find.byType(CardsWrapper),
                  ),
                  matching: find.byType(Focus),
                )
                .first,
          )
          .focusNode!;
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      final warmEntries = cache.currentSize;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      final heroPhoto = find.descendant(
        of: find.byType(CharacterDetailsScreen),
        matching: _photos,
      );
      await _waitFor(tester, () => heroPhoto.evaluate().isNotEmpty);
      expect(opened, ['Main-0']);
      expect(tester.getSize(heroPhoto), const Size(168, 236));
      expect(await _paintedColors(tester, heroPhoto), (_top, _bottom));
      final hero = tester.widget<RawImage>(heroPhoto).image!;
      expect((hero.width, hero.height), (448, 672));
      expect(cache.currentSize, warmEntries);
      final heroCopy = hero.clone();
      addTearDown(heroCopy.dispose);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      expect(firstPhoto, findsOneWidget);
      expect(
        tester.widget<RawImage>(firstPhoto).image!.isCloneOf(heroCopy),
        isTrue,
      );
      expect(railPosition('Main').pixels, 0);

      final position = railPosition('Main');
      position.jumpTo(position.maxScrollExtent);
      await _waitFor(
        tester,
        () => photoFor(card('Main', 9)).evaluate().isNotEmpty,
      );
      expect(await _paintedColors(tester, photoFor(card('Main', 9))), (
        _top,
        _bottom,
      ));
      await tester.tap(
        find.byKey(const ValueKey('details-character-Main-more')),
      );
      expect(more, ['Main']);

      await tester.tap(find.text(animeWitcherRelatedTabLabel));
      await tester.pumpAndSettle();
      await tester.tap(charactersTab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 400));
      await _waitFor(tester, () => firstPhoto.evaluate().isNotEmpty);
      expect(railPosition('Main').pixels, 0);
      expect(railPosition('Supporting').pixels, 0);
      expect(await _paintedColors(tester, firstPhoto), (_top, _bottom));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'retains cover for a landscape source and original Standard key',
    (tester) async {
      final originalMode = highQualityArtwork.value;
      highQualityArtwork.value = true;
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2;
      final cache = PaintingBinding.instance.imageCache;
      cache.clear();
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value = originalMode;
        cache
          ..clear()
          ..clearLiveImages();
      });

      const url = 'https://character.fixture.invalid/landscape.png';
      await tester.runAsync(() async {
        await manager.putFile(url, await _png(1800, 900), fileExtension: 'png');
      });
      await tester.pumpWidget(
        RepaintBoundary(
          key: _boundary,
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 110,
                  height: 198,
                  child: CharacterPosterCard(
                    character: const AnimeWitcherCharacterHit(
                      id: 'landscape',
                      name: 'Landscape',
                      imageUrl: url,
                    ),
                    onTap: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _waitFor(tester, () => _photos.evaluate().isNotEmpty);
      final high = tester.widget<RawImage>(_photos).image!;
      expect((high.width, high.height), (1280, 640));
      expect(await _paintedColors(tester, _photos), (_top, _bottom));

      highQualityArtwork.value = false;
      await _waitFor(
        tester,
        () => _photos
            .evaluate()
            .map((element) => (element.widget as RawImage).image!.width)
            .contains(320),
      );
      const nativeProvider = CachedNetworkImageProvider(url);
      final standardKey = await ResizeImage(
        nativeProvider,
        width: 320,
      ).obtainKey(ImageConfiguration.empty);
      expect(cache.statusForKey(standardKey).tracked, isTrue);
      expect(await _paintedColors(tester, _photos), (_top, _bottom));
    },
  );

  testWidgets(
    'portraits share desktop image keys and respond to a different viewport width',
    (tester) async {
      final originalMode = highQualityArtwork.value;
      highQualityArtwork.value = true;
      tester.view.physicalSize = const Size(2560, 1440);
      tester.view.devicePixelRatio = 2;
      final cache = PaintingBinding.instance.imageCache;
      void clear() => cache
        ..clear()
        ..clearLiveImages();
      clear();
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value = originalMode;
        clear();
      });

      const url = 'https://character.fixture.invalid/shared-desktop.png';
      await tester.runAsync(() async {
        await manager.putFile(
          url,
          await _png(1800, 2700),
          fileExtension: 'png',
        );
      });
      debugPrint('ARTWORK_0026_TEST_BEGIN');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RepaintBoundary(
              key: _boundary,
              child: Wrap(
                children: [
                  for (var i = 0; i < 24; i++)
                    SizedBox(
                      width: 84,
                      height: 120,
                      child: CharacterPortraitImage(
                        url: url,
                        name: 'Character $i',
                        radius: 8,
                        standardWidth: 84,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      bool allExactly(int w, int h) {
        final images = tester.widgetList<RawImage>(_photos).toList();
        return images.length == 24 &&
            images.every(
              (image) => image.image!.width == w && image.image!.height == h,
            );
      }

      Future<void> capture(String phase, int width, int height) async {
        await _waitFor(tester, () => allExactly(width, height));
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_boundary),
        );
        final digest = (await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final bytes = (await image.toByteData())!;
            return sha256.convert(Uint8List.sublistView(bytes)).toString();
          } finally {
            image.dispose();
          }
        }))!;
        debugPrint('ARTWORK_PORTRAIT_BUDGET $phase ${width}x$height $digest');
      }

      await capture('wide', 598, 896);
      expect(cache.currentSize, 1);

      // A height-only resize within desktop landscape changes no decode key.
      tester.view.physicalSize = const Size(2560, 1600);
      await capture('height-only', 598, 896);
      expect(cache.currentSize, 1);

      tester.view.physicalSize = const Size(1960, 1440);
      await capture('narrow', 512, 768);
      expect(cache.currentSize, 2);

      // The same logical width in portrait must use the portrait floor and
      // not the former landscape budget. A later visit reuses the earlier key.
      tester.view.physicalSize = const Size(2560, 2800);
      await capture('portrait', 448, 672);
      expect(cache.currentSize, 3);
      tester.view.physicalSize = const Size(2560, 1440);
      await capture('wide-return', 598, 896);
      expect(cache.currentSize, 3);

      // Different DPR at the same logical viewport still sizes the decode
      // independently; the memo stores only the shared logical dimensions.
      tester.view.devicePixelRatio = 1.5;
      tester.view.physicalSize = const Size(1920, 1080);
      await capture('dpr-only', 427, 640);
      expect(cache.currentSize, 4);
      debugPrint('ARTWORK_0026_TEST_END');
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('bad and missing art keep the labelled fallback', (tester) async {
    const corruptedUrl = 'https://character.fixture.invalid/corrupt.png';
    await tester.runAsync(() async {
      await manager.putFile(
        corruptedUrl,
        Uint8List.fromList([0, 1, 2, 3]),
        fileExtension: 'png',
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              for (final (id, image) in [
                ('invalid', corruptedUrl),
                ('missing', ''),
              ])
                SizedBox(
                  width: 110,
                  height: 198,
                  child: CharacterPosterCard(
                    character: AnimeWitcherCharacterHit(
                      id: id,
                      name: id,
                      imageUrl: image,
                    ),
                    onTap: () {},
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => find.byType(ThumbnailErrorPlaceholder).evaluate().length == 2,
    );
    expect(_photos, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
