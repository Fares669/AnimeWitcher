import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:octo_image/octo_image.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../../support/test_fonts.dart';

const _frame = ValueKey<String>('watch-artwork-frame');
const _origin = 'https://watch-artwork.test';
const _stock = bool.fromEnvironment('STOCK_WATCH_ARTWORK');

final class _LocalPaths extends PathProviderPlatform {
  _LocalPaths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _PosterFiles extends BaseCacheManager {
  _PosterFiles(this.file, this.newFile);

  final package_file.File file;
  final package_file.File newFile;
  final requested = <String>[];

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    requested.add(url);
    if (url.endsWith('unavailable.png')) throw const HttpException('404');
    yield FileInfo(
      url.endsWith('new.png') ? newFile : file,
      FileSource.Cache,
      DateTime(2045),
      url,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<File> _portrait(Directory directory, String name, Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawColor(color, BlendMode.src)
    ..drawRect(
      const Rect.fromLTWH(190, 0, 620, 480),
      Paint()..color = const Color(0xffccbc6f),
    )
    ..drawOval(
      const Rect.fromLTWH(350, 50, 180, 90),
      Paint()..color = const Color(0xff3867a8),
    );
  final picture = recorder.endRecording();
  final image = await picture.toImage(960, 480);
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return await File('${directory.path}/$name').writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Finder _images(int index) => find.descendant(
  of: find.byKey(ValueKey('cw-$index')),
  matching: find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.image != null,
  ),
);

Future<void> _waitFor(WidgetTester tester, bool Function() check) async {
  for (var i = 0; i < 80 && !check(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(check(), isTrue);
  await tester.pumpAndSettle();
}

Future<String> _digest(WidgetTester tester) async {
  final layer = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await tester.runAsync(() async {
    final image = await layer.toImage();
    try {
      final rgba = (await image.toByteData())!;
      return sha256.convert(rgba.buffer.asUint8List()).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('watch progress and hover reuse mounted artwork and fallbacks', (
    tester,
  ) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('watch-artwork-'),
    ))!;
    final files = (await tester.runAsync(
      () async => [
        await _portrait(directory, 'episode.png', const Color(0xff321824)),
        await _portrait(directory, 'new.png', const Color(0xffb45177)),
      ],
    ))!;
    const fs = LocalFileSystem();
    final cache = _PosterFiles(fs.file(files[0].path), fs.file(files[1].path));
    final savedPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _LocalPaths(directory.path);
    final savedCache = (await tester.runAsync(() async {
      final original = CachedNetworkImageProvider.defaultCacheManager;
      await original.getFileFromCache('watch-artwork-fixture-initialization');
      return original;
    }))!;
    CachedNetworkImageProvider.defaultCacheManager = cache;
    final savedQuality = highQualityArtwork.value;
    highQualityArtwork.value = false;
    imageCache
      ..clear()
      ..clearLiveImages();
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      highQualityArtwork.value = savedQuality;
      CachedNetworkImageProvider.defaultCacheManager = savedCache;
      PathProviderPlatform.instance = savedPaths;
      imageCache
        ..clear()
        ..clearLiveImages();
      directory.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(1300, 920);
    tester.view.devicePixelRatio = 1;
    await tester.runAsync(
      () => TestFonts.loadFamily('Readex Pro', [
        'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
        'assets/fonts/readex_pro/ReadexPro-Bold.ttf',
      ]),
    );

    late StateSetter update;
    var position = 12;
    var newArt = false;
    final items = List.generate(
      6,
      (i) => MultimediaItem(
        title: 'اختبار المتابعة $i',
        url: 'https://titles.test/$i',
        bannerUrl: '$_origin/$i/banner.png',
        posterUrl: '$_origin/$i/poster.png',
        contentType: MultimediaContentType.anime,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(fontFamily: 'Readex Pro'),
          builder: (_, child) => RepaintBoundary(key: _frame, child: child),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, set) {
                update = set;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      SizedBox(
                        key: ValueKey('cw-$i'),
                        width: i == 0 && newArt ? 320 : 260,
                        height: 150,
                        child: ContinueWatchingCard(
                          width: i == 0 && newArt ? 320 : 260,
                          historyItem: HistoryItem(
                            item: items[i],
                            position: position,
                            duration: 100,
                            episode: newArt && i == 0 ? 8 : 7,
                            timestamp: position,
                            episodePosterUrl: i == 1
                                ? '$_origin/unavailable.png'
                                : i == 0 && newArt
                                ? '$_origin/new.png'
                                : '$_origin/$i/episode.png',
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => List.generate(
        6,
        (i) => _images(i).evaluate().length,
      ).every((count) => count == 1),
    );
    final artworkConfigs = <ArtworkDecode>{};
    final attachedImages = <OctoImage>{};
    final frames = <String>[];
    Future<void> takeSample() async {
      final configs = tester.widgetList<ArtworkDecode>(
        find.byType(ArtworkDecode),
      );
      expect(configs, hasLength(7));
      artworkConfigs.addAll(configs);
      final leaves = tester.widgetList<OctoImage>(
        find.byType(OctoImage),
      );
      expect(leaves, hasLength(7));
      attachedImages.addAll(leaves);
      expect(
        tester
            .widgetList<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .map((progress) => progress.value),
        List.filled(6, position / 100),
      );
      frames.add(await _digest(tester));
    }

    await takeSample();
    final requested = cache.requested.toList();
    expect(requested, contains('$_origin/unavailable.png'));
    expect(requested, contains('$_origin/1/banner.png'));
    expect(requested, isNot(contains('$_origin/1/poster.png')));
    for (final next in [23, 41, 58, 76]) {
      update(() => position = next);
      await tester.pumpAndSettle();
      await takeSample();
    }
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: const Offset(1200, 800));
    await pointer.moveTo(tester.getCenter(find.byKey(const ValueKey('cw-0'))));
    await tester.pumpAndSettle();
    await takeSample();
    await pointer.removePointer();
    await tester.pumpAndSettle();

    // All six cards reached exact fallback/loaded frames without additional
    // cache requests during progress or hover updates.
    expect(cache.requested, requested);
    expect(artworkConfigs.length, _stock ? greaterThan(7) : 7);
    // An already-mounted fallback can refresh its own leaf during image
    // completion; it must not follow every progress/hover rebuild.
    expect(
      attachedImages.length,
      _stock ? greaterThan(8) : inInclusiveRange(7, 8),
    );
    debugPrint(
      'art0096 configs=${artworkConfigs.length} '
      'leaves=${attachedImages.length} frames=${frames.join(',')}',
    );

    update(() => newArt = true);
    await tester.pump();
    await _waitFor(
      tester,
      () =>
          _images(0).evaluate().isNotEmpty &&
          tester.widget<RawImage>(_images(0)).image!.width == 320,
    );
    expect(cache.requested.last, '$_origin/new.png');
    expect(tester.widget<RawImage>(_images(0)).image!.height, 160);
    final newArtFrame = await _digest(tester);
    highQualityArtwork.value = true;
    await tester.pump();
    await _waitFor(
      tester,
      () =>
          _images(0).evaluate().isNotEmpty &&
          tester.widget<RawImage>(_images(0)).image!.width == 448,
    );
    final switchedFrame = await _digest(tester);
    debugPrint('art0096 changed=$newArtFrame,$switchedFrame');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
