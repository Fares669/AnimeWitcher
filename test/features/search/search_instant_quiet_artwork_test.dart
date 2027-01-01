import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _baseline = bool.fromEnvironment('STOCK_INSTANT_ARTWORK');
const _boundary = ValueKey<String>('instant-artwork-view');

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _MeasuredFile implements package_file.File {
  _MeasuredFile(this.file);
  final package_file.File file;
  int dartBytes = 0;
  @override
  String get path => file.path;
  @override
  package_file.FileSystem get fileSystem => file.fileSystem;
  @override
  Future<Uint8List> readAsBytes() async {
    final bytes = await file.readAsBytes();
    dartBytes += bytes.length;
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Files extends BaseCacheManager {
  _Files(this.stale, this.fresh);
  final _MeasuredFile stale;
  final _MeasuredFile fresh;
  final requested = <(String, bool)>[];
  final resume = Completer<void>();
  int chunks = 0;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    requested.add((url, withProgress));
    final refreshing = url.endsWith('/0');
    if (!refreshing && withProgress) {
      for (var i = 1; i <= 4; i++) {
        chunks++;
        yield DownloadProgress(url, 100000, 32 * i);
      }
    }
    yield FileInfo(
      stale,
      refreshing ? FileSource.Cache : FileSource.Online,
      DateTime.utc(refreshing ? 2000 : 2100),
      url,
    );
    if (refreshing) {
      await resume.future;
      // CacheManager suppresses progress after returning a stale cached file.
      yield FileInfo(fresh, FileSource.Online, DateTime.utc(2100), url);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _aspectCharacters = [('tall', 340, 1020), ('wide', 510, 340), ('ultrawide', 510, 120)];
String _aspectUrl(String name) => 'https://artwork.fixture.invalid/character-aspect-$name.png';

Future<Uint8List> _png(int index, {int width = 340, int height = 510}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(
      Color.fromARGB(255, 91 + index * 19, 127 - index * 11, 78 + index * 29),
      ui.BlendMode.src,
    );
  for (var i = 0; i < 13; i++) {
    canvas.drawRect(
      Rect.fromLTRB(17.0 * i, 9.0 * i, 17.0 * i + 55, 9.0 * i + 218),
      Paint()
        ..color = Color.fromARGB(
          255,
          210 - i * 7,
          index * 13 + i * 9,
          21 + i * 11,
        ),
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return data.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Future<String> _digest(ui.Image image) async {
  final data = (await image.toByteData())!;
  return sha256.convert(data.buffer.asUint8List()).toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late PathProviderPlatform originalPaths;
  late Map<String, Uint8List> fixtures;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('instant-artwork-pairs-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(temp.path);
    await posterCacheManager.config.repo.open();
    await posterCacheManager.config.repo.close();
    await posterCacheManager.config.fileSystem.createFile('initialization');
    fixtures = {
      for (final (index, id) in ['top', 'related', 'other', 'cast'].indexed)
        'https://artwork.fixture.invalid/$id.png': await _png(index),
    };
    for (final entry in fixtures.entries) {
      await posterCacheManager.putFile(
        entry.key,
        entry.value,
        fileExtension: 'png',
      );
    }
    for (final (index, (name, width, height)) in _aspectCharacters.indexed) {
      await posterCacheManager.putFile(
        _aspectUrl(name),
        await _png(index + 4, width: width, height: height),
        fileExtension: 'png',
      );
    }
  });

  tearDownAll(() async {
    await posterCacheManager.dispose();
    PathProviderPlatform.instance = originalPaths;
    await temp.delete(recursive: true);
  });

  for (final (platform, dpr) in [
    (TargetPlatform.linux, 1.0),
    (TargetPlatform.android, 2.0),
    (TargetPlatform.windows, 2.0),
  ]) {
    testWidgets(
      'instant artwork keeps real disk images, sizes, focus, and pixels ($platform $dpr)',
      (tester) async {
        final originalFallback = artworkFallbackEnabled.value;
        final originalReachability = malArtworkUnreachable.value;
        artworkFallbackEnabled.value = false;
        malArtworkUnreachable.value = false;
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = const Size(1024, 980) * dpr;
        final cache = PaintingBinding.instance.imageCache;
        cache
          ..clear()
          ..clearLiveImages();
        addTearDown(() {
          artworkFallbackEnabled.value = originalFallback;
          malArtworkUnreachable.value = originalReachability;
          tester.view.reset();
          cache
            ..clear()
            ..clearLiveImages();
        });
        final urls = fixtures.keys.toList();
        final items = <MultimediaItem>[
          for (final (index, name) in [
            'Alpha',
            'Alpha: sequel',
            'Other',
          ].indexed)
            MultimediaItem(
              title: name,
              url: 'item-$index',
              posterUrl: urls[index],
              contentType: MultimediaContentType.series,
            ),
        ];
        final char = Actor(id: 'actor', name: 'Character', image: urls[3]);
        MultimediaItem? opened;
        Actor? chosen;
        final focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          ProviderScope(
            child: RepaintBoundary(
              key: _boundary,
              child: MaterialApp(
                locale: const Locale('ar'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: SearchInstantResults(
                    items: items,
                    characters: [char],
                    loading: false,
                    firstFocusNode: focus,
                    onOpen: (item) => opened = item,
                    onOpenCharacter: (actor) => chosen = actor,
                    onSeeAll: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        Finder decoded = find.byWidgetPredicate(
          (w) => w is RawImage && w.image != null,
        );
        for (
          var attempt = 0;
          attempt < 120 && decoded.evaluate().length < 5;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle();
        expect(decoded, findsNWidgets(5));
        final entrySet = <(String, int, int)>{};
        int privateProviders = 0;
        for (final e in find.byType(FallbackPosterImage).evaluate()) {
          final widget = e.widget as FallbackPosterImage;
          final target = find.descendant(
            of: find.byWidget(widget),
            matching: find.byType(OctoImage),
          );
          final octo = tester.widget<OctoImage>(target);
          expect(octo.fit, BoxFit.cover);
          expect(octo.fadeInDuration, const Duration(milliseconds: 120));
          expect(octo.fadeOutDuration, Duration.zero);
          expect(octo.gaplessPlayback, isTrue);
          final encoded = octo.image is ResizeImage
              ? (octo.image as ResizeImage).imageProvider
              : octo.image is CachedNetworkImageProvider
              ? octo.image
              : (octo.image as dynamic).source as CachedNetworkImageProvider;
          final ordinary = CachedNetworkImageProvider(
            widget.imageUrl,
            cacheManager: posterCacheManager,
          );
          expect(encoded, ordinary);
          expect(ordinary, encoded);
          expect(encoded.hashCode, ordinary.hashCode);
          if (encoded is QueuedPosterImageProvider) {
            expect(encoded.reportProgress, isFalse);
            privateProviders++;
          }
          final raw = tester
              .widget<RawImage>(
                find.descendant(of: find.byWidget(widget), matching: decoded),
              )
              .image!;
          expect(raw.width, lessThanOrEqualTo(widget.memCacheWidth!));
          if (widget.imageUrl == urls[3]) {
            final expected = !_baseline && dpr < 2 ? 85 : 170;
            expect(raw.width, expected);
            expect(raw.height, closeTo(expected * 1.5, 1));
            expect(widget.coverDecodeSize, !_baseline && dpr < 2 ? const Size.square(85) : null);
          }
          entrySet.add((
            widget.imageUrl.split('/').last,
            raw.width,
            raw.height,
          ));
        }
        final expectQuiet = !_baseline && platform != TargetPlatform.windows;
        expect(privateProviders, expectQuiet ? 5 : 0);
        final render = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_boundary),
        );
        final raster = (await tester.runAsync(() async {
          final frame = await render.toImage();
          try {
            return await _digest(frame);
          } finally {
            frame.dispose();
          }
        }))!;
        final sizes = entrySet.map((e) => '${e.$1}:${e.$2}x${e.$3}').toList()
          ..sort();
        debugPrint(
          'INSTANT_ART_ROUTE ${platform.name}/$dpr sizes=${sizes.join(',')} raster=$raster quiet=$privateProviders',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('search-instant-open')),
        );
        expect(opened, same(items.first));
        await tester.tap(
          find.byKey(const ValueKey<String>('search-instant-character-actor')),
        );
        expect(chosen, same(char));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  testWidgets('character bubbles size actual disk covers for DPR and aspect without worsening legacy cap', (tester) async {
    final oldFallback = artworkFallbackEnabled.value;
    final oldReachability = malArtworkUnreachable.value;
    artworkFallbackEnabled.value = false;
    malArtworkUnreachable.value = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 980);
    final cache = PaintingBinding.instance.imageCache;
    cache..clear()..clearLiveImages();
    addTearDown(() {
      artworkFallbackEnabled.value = oldFallback;
      malArtworkUnreachable.value = oldReachability;
      tester.view.reset();
      cache..clear()..clearLiveImages();
    });
    final actors = [for (final (name, _, _) in _aspectCharacters)
      Actor(id: name, name: name, image: _aspectUrl(name))];
    Actor? opened;
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SearchInstantResults(items: const [], characters: actors,
        loading: false, onOpen: (_) {}, onOpenCharacter: (actor) => opened = actor, onSeeAll: () {})),
    )));
    Finder bubble(String name) => find.byKey(ValueKey<String>('search-instant-character-$name'));
    Finder raw(String name) => find.descendant(of: bubble(name), matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null));
    Finder octo(String name) => find.descendant(of: bubble(name), matching: find.byType(OctoImage));
    String? unchangedWide;
    for (final dpr in [1.0, 1.5, 2.0]) {
      tester.view.physicalSize = const Size(1024, 980) * dpr;
      tester.view.devicePixelRatio = dpr;
      await tester.pump();
      final expected = _baseline || dpr >= 2 ? [170, 170, 170] : dpr == 1 ? [85, 128, 170] : [128, 170, 170];
      final keys = <Object>[];
      for (final (name, _, _) in _aspectCharacters) {
        final image = tester.widget<OctoImage>(octo(name)).image;
        final key = await image.obtainKey(ImageConfiguration.empty);
        keys.add(key);
        final ordinary = CachedNetworkImageProvider(_aspectUrl(name), cacheManager: posterCacheManager);
        final legacy = await ResizeImage.resizeIfNeeded(170, null, ordinary).obtainKey(ImageConfiguration.empty);
        final CachedNetworkImageProvider encoded = (image is ResizeImage ? image.imageProvider : image is CachedNetworkImageProvider ? image : (image as dynamic).source) as CachedNetworkImageProvider;
        expect(encoded, ordinary);
        expect(encoded.cacheManager, same(posterCacheManager));
        expect(key, _baseline || dpr >= 2 ? legacy : isNot(legacy));
      }
      bool ready() => _aspectCharacters.indexed.every((entry) {
        final (index, (name, _, _)) = entry;
        final images = tester.widgetList<RawImage>(raw(name));
        return images.any((widget) => widget.image?.width == expected[index]) && cache.statusForKey(keys[index]).keepAlive;
      });
      for (var attempt = 0; attempt < 120 && !ready(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      expect(ready(), isTrue);
      var decodedBytes = 0;
      var legacyBytes = 0;
      for (final (index, (name, width, height)) in _aspectCharacters.indexed) {
        final rawWidget = tester.widget<RawImage>(raw(name).first);
        final frame = rawWidget.image!;
        expect(frame.width, expected[index]);
        expect(frame.width, lessThanOrEqualTo(170));
        expect(frame.height, closeTo(frame.width * height / width, 1));
        expect(rawWidget.fit, BoxFit.cover);
        expect(tester.getSize(raw(name).first), const Size.square(68));
        expect(find.ancestor(of: raw(name).first, matching: find.byType(ClipOval)), findsOneWidget);
        final oldHeight = (170 * height / width).round();
        if (170 >= 68 * dpr && oldHeight >= 68 * dpr) {
          expect(frame.width, greaterThanOrEqualTo(68 * dpr));
          expect(frame.height, greaterThanOrEqualTo(68 * dpr));
        } else {
          expect(frame.width, 170);
          expect(frame.height, closeTo(oldHeight, 1));
        }
        if (name == 'ultrawide') {
          final digest = (await tester.runAsync(() => _digest(frame)))!;
          if (unchangedWide == null) {
            unchangedWide = digest;
          } else {
            expect(digest, unchangedWide, reason: 'equal legacy-capped decode pixels');
          }
        }
        decodedBytes += frame.width * frame.height * 4;
        legacyBytes += 170 * oldHeight * 4;
      }
      if (!_baseline && dpr < 2) expect(decodedBytes, lessThan(legacyBytes));
      debugPrint('INSTANT_CHARACTER_BYTES dpr=$dpr rgba=$decodedBytes legacy=$legacyBytes');
    }
    await tester.tap(bubble('tall'));
    expect(opened, same(actors.first));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  test('quiet poster native loader preserves cold and stale refresh images', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final cache = PaintingBinding.instance.imageCache;
    cache
      ..clear()
      ..clearLiveImages();
    addTearDown(
      () => cache
        ..clear()
        ..clearLiveImages(),
    );
    final staleBytes = fixtures.values.first;
    final freshBytes = fixtures.values.last;
    const fs = LocalFileSystem();
    final stale = _MeasuredFile(fs.file('${temp.path}/instant-stale.png'));
    final fresh = _MeasuredFile(fs.file('${temp.path}/instant-fresh.png'));
    await stale.file.writeAsBytes(staleBytes, flush: true);
    await fresh.file.writeAsBytes(freshBytes, flush: true);
    final files = _Files(stale, fresh);
    final requests = <(ImageStream, ImageStreamListener)>[];
    final frames = <String, List<ui.Image>>{};
    final errors = <Object>[];
    int chunkEvents = 0;
    for (var i = 0; i < 5; i++) {
      final url = 'https://artwork-fixture.invalid/measured/$i';
      final source = QueuedPosterImageProvider.quietPosterDisk(
        url,
        cache: files,
      );
      final before = CachedNetworkImageProvider(url, cacheManager: files);
      expect(before, source);
      expect(source, before);
      expect(before.hashCode, source.hashCode);
      final provider = ResizeImage.resizeIfNeeded(170, null, source);
      final stream = provider.resolve(const ImageConfiguration());
      final target = frames[url] = [];
      final listener = ImageStreamListener(
        (info, _) {
          target.add(info.image.clone());
          info.dispose();
        },
        onError: (error, _) => errors.add(error),
        onChunk: (_) => chunkEvents++,
      );
      stream.addListener(listener);
      requests.add((stream, listener));
    }
    addTearDown(() {
      for (final (stream, listener) in requests) {
        stream.removeListener(listener);
      }
      for (final images in frames.values) {
        for (final image in images) {
          image.dispose();
        }
      }
    });
    Future<void> wait(bool Function() finished) async {
      final timer = Stopwatch()..start();
      while (!finished() &&
          errors.isEmpty &&
          timer.elapsed < const Duration(seconds: 9)) {
        await Future<void>.delayed(const Duration(milliseconds: 8));
      }
      expect(errors, isEmpty);
      expect(finished(), isTrue);
    }

    await wait(() => frames.values.every((slot) => slot.length == 1));
    expect(files.requested, hasLength(5));
    expect(
      files.requested.map((entry) => entry.$1).toSet(),
      frames.keys.toSet(),
    );
    expect(files.requested.map((entry) => entry.$2), List.filled(5, _baseline));
    final coldChunks = files.chunks;
    final coldBytes = stale.dartBytes;
    expect(coldChunks, _baseline ? 16 : 0);
    expect(coldBytes, _baseline ? 5 * staleBytes.length : 0);
    files.resume.complete();
    await wait(() => frames.values.first.length == 2);
    expect(files.chunks - coldChunks, 0);
    expect(fresh.dartBytes, _baseline ? freshBytes.length : 0);
    expect(chunkEvents, _baseline ? 16 : 0);
    for (final images in frames.values) {
      for (final image in images) {
        expect((image.width, image.height), (170, 255));
      }
    }
    final initial = await _digest(frames.values.first.first);
    final updated = await _digest(frames.values.first.last);
    expect(updated, isNot(initial));
    for (final images in frames.values.skip(1)) {
      expect(await _digest(images.single), initial);
    }
    expect(files.requested, hasLength(5));
    debugPrint(
      'INSTANT_ART_STREAM requests=5 progress=${files.requested.where((e) => e.$2).length} cold_chunks=$coldChunks refresh_chunks=${files.chunks - coldChunks} cold_dart_bytes=$coldBytes fresh_dart_bytes=${fresh.dartBytes} raster=$initial,$updated',
    );
  }, skip: !Platform.isLinux);
}
