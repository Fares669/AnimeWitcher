import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_anime_news.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/news/presentation/open_news.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as package_file;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';

const _nativeCoverUrl = 'https://fixture.invalid/news-native-cover.png';
const _open = ValueKey('open-actual-news');
const _compactBoundary = ValueKey('compact-news-pixels');
const _coverageColor = Color(0xff244e9f);
const _otherColor = Color(0xffd77538);
const _artSize = Size(1920, 1080);
const _wideArtSize = Size(1920, 240);

Finder get findByNewsRoute => find.byType(NewsListScreen);

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _MeasuredNewsFile implements package_file.File {
  _MeasuredNewsFile(this.delegate, this.onRead);
  final package_file.File delegate;
  final void Function(int bytes) onRead;

  @override
  String get path => delegate.path;

  @override
  package_file.FileSystem get fileSystem => delegate.fileSystem;

  @override
  Future<Uint8List> readAsBytes() async {
    final bytes = await delegate.readAsBytes();
    onRead(bytes.length);
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MeasuredNewsCache extends CacheManager {
  _MeasuredNewsCache(super.config);
  final fileEvents = <String, int>{};
  final dartReads = <String, int>{};
  final dartBytes = <String, int>{};

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => super.getFileStream(
    url,
    key: key,
    headers: headers,
    withProgress: withProgress,
  ).map((response) {
    if (response is! FileInfo || url != _nativeCoverUrl) return response;
    fileEvents.update(url, (count) => count + 1, ifAbsent: () => 1);
    return FileInfo(
      _MeasuredNewsFile(response.file, (bytes) {
        dartReads.update(url, (count) => count + 1, ifAbsent: () => 1);
        dartBytes.update(url, (count) => count + bytes, ifAbsent: () => bytes);
      }),
      response.source,
      response.validTill,
      response.originalUrl,
      statusCode: response.statusCode,
    );
  });
}

class _FixtureHome extends HomeData {
  _FixtureHome(this.news);
  final List<NewsItem> news;
  @override
  HomeState build() => HomeSuccess(const {}, news: news);
}

class _NewsSource extends Fake implements AnimeWitcherProvider {
  final calls = <(int, int)>[];
  List<NewsItem> refresh = [];
  @override
  String get packageName => 'compact.fixture';

  @override
  String get name => 'Compact News fixture';

  @override
  String get mainUrl => 'https://fixture.invalid';

  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<ProviderNewsPage> getNewsPage({int offset = 0, int limit = 20}) async {
    calls.add((offset, limit));
    return ProviderNewsPage(items: refresh, nextOffset: 20, hasMore: false);
  }
}

class _PreviewAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _PreviewHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
}

class _PreviewCatalog extends AnimeWitcherNativeProvider {
  _PreviewCatalog(this.items, Dio dio, StorageService storage)
    : super(dio, SettingsRepository(storage));

  final List<NewsItem> items;
  final requests = <(String, int)>[];

  @override
  Future<ProviderNewsPage> getAnimeNewsPage(
    String animeId, {
    int offset = 0,
  }) async {
    requests.add((animeId, offset));
    return ProviderNewsPage(items: items, nextOffset: 10, hasMore: false);
  }
}

class _CountedNewsCard extends NewsCard {
  const _CountedNewsCard({required super.item, required this.onBuild})
    : super(compact: false);

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return super.build(context);
  }
}

Future<Uint8List> _png(Size size, Color color, {bool patterned = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..drawColor(color, BlendMode.src);
  if (patterned) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          Offset(size.width, size.height),
          const [Color(0xff168ee1), Color(0xffe1bb7c), Color(0xff381815)],
          const [0.0, 0.5, 1.0],
        ),
    );
    // A high-contrast subject and headline-like strokes stress sampling at
    // ordinary cover edges, unlike the existing single-color parity crops.
    canvas.drawOval(
      Rect.fromLTWH(100, 160, size.width * 0.55, size.height * 0.7),
      Paint()..color = const Color(0xff17534c),
    );
    for (var i = 0; i < 5; i++) {
      canvas.drawRRect(
        RRect.fromLTRBR(
          1109,
          320.0 + 77 * i,
          1701.0 - i * 64,
          345.0 + 77 * i,
          const Radius.circular(5),
        ),
        Paint()..color = const Color(0xffeee9a6),
      );
    }
  }
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size.width.toInt(), size.height.toInt());
  picture.dispose();
  try {
    final encoded = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return encoded.buffer.asUint8List(
      encoded.offsetInBytes,
      encoded.lengthInBytes,
    );
  } finally {
    image.dispose();
  }
}

Future<void> _settleArt(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue, reason: 'News decoded image must be ready');
  await tester.pumpAndSettle();
}

Future<void> _launch(
  WidgetTester tester, {
  required List<NewsItem> initial,
  required _NewsSource provider,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeProviderProvider.overrideWithValue(provider),
        homeDataProvider.overrideWith(() => _FixtureHome(initial)),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: TextButton(
              key: _open,
              onPressed: () => openNewsScreen(context, ref),
              child: const Text('الأخبار'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_open));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late BaseCacheManager originalCache;
  late _MeasuredNewsCache localCache;
  late int nativeCoverBytes;
  final requests = <String, int>{};
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('aw-news-grid-art-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    originalCache = CachedNetworkImageProvider.defaultCacheManager;
    final coverage = await _png(_artSize, _coverageColor);
    final wide = await _png(_wideArtSize, _otherColor);
    final featured = await _png(_artSize, _coverageColor, patterned: true);
    localCache = _MeasuredNewsCache(
      Config(
        'aw_news_fixture',
        repo: JsonCacheInfoRepository(databaseName: 'aw_news_fixture'),
        fileService: HttpFileService(
          httpClient: MockClient((request) async {
            final path = request.url.path;
            requests.update(path, (value) => value + 1, ifAbsent: () => 1);
            return http.Response.bytes(
              path.contains('ultrawide')
                  ? wide
                  : path.contains('compact')
                  ? featured
                  : coverage,
              200,
              headers: const {
                HttpHeaders.cacheControlHeader: 'max-age=3600',
                HttpHeaders.contentTypeHeader: 'image/png',
              },
            );
          }),
        ),
      ),
    );
    CachedNetworkImageProvider.defaultCacheManager = localCache;
    for (final (width, high) in [
      (844.0, false),
      (1260.0, false),
      (844.0, true),
      (390.0, false),
    ]) {
      for (final suffix in ['coverage', 'ultrawide']) {
        final path = '/news-$width-$high-$suffix.png';
        await localCache.getSingleFile('https://fixture.invalid$path');
      }
    }
    await localCache.getSingleFile(
      'https://fixture.invalid/news-compact-coverage.png',
    );
    await localCache.getSingleFile(
      'https://fixture.invalid/news-compact-ultrawide.png',
    );
    nativeCoverBytes = await (await localCache.getSingleFile(_nativeCoverUrl)).length();
  });
  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalCache;
    try {
      await localCache.dispose();
      await directory.delete(recursive: true);
    } finally {
      PathProviderPlatform.instance = originalPaths;
    }
  });

  testWidgets(
    'native News cover avoids encoded Dart copies with identical key and pixels',
    (tester) async {
      final oldQuality = highQualityArtwork.value;
      final oldPlatform = debugDefaultTargetPlatformOverride;
      addTearDown(() {
        highQualityArtwork.value = oldQuality;
        debugDefaultTargetPlatformOverride = oldPlatform;
        imageCache..clear()..clearLiveImages();
      });
      highQualityArtwork.value = true;
      final keys = <Object>[];
      Uint8List? nativePixels;
      for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
        debugDefaultTargetPlatformOverride = platform;
        imageCache..clear()..clearLiveImages();
        final beforeFiles = localCache.fileEvents[_nativeCoverUrl] ?? 0;
        final beforeReads = localCache.dartReads[_nativeCoverUrl] ?? 0;
        final beforeBytes = localCache.dartBytes[_nativeCoverUrl] ?? 0;
        await tester.pumpWidget(const MaterialApp(home: Scaffold(body: NewsCard(
          item: NewsItem(id: 'native-cover', title: 'Cover', imageUrl: _nativeCoverUrl),
          compact: false,
          galleryCoverSize: (512, 256),
        ))));
        final raw = find.descendant(
          of: find.byType(NewsCard),
          matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
        );
        await _settleArt(tester, () => raw.evaluate().isNotEmpty);
        final frame = tester.widget<RawImage>(raw.first).image!;
        expect((frame.width, frame.height), (512, 288));
        expect(tester.widget<RawImage>(raw.first).fit, BoxFit.cover);
        final rgba = (await tester.runAsync(() => frame.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
        final pixels = Uint8List.sublistView(rgba);
        expect(rgba.getUint32(0), 0x244e9fff);
        expect(rgba.getUint32(rgba.lengthInBytes - 4), 0x244e9fff);
        if (nativePixels == null) {
          nativePixels = pixels;
        } else {
          expect(listEquals(nativePixels, pixels), isTrue);
        }
        final octo = tester.widget<OctoImage>(find.descendant(
          of: find.byType(NewsCard),
          matching: find.byType(OctoImage),
        ));
        final key = await octo.image.obtainKey(ImageConfiguration.empty);
        keys.add(key);
        expect(imageCache.statusForKey(key).keepAlive, isTrue);
        final native = platform == TargetPlatform.linux;
        expect((localCache.fileEvents[_nativeCoverUrl] ?? 0) - beforeFiles, 1);
        expect((localCache.dartReads[_nativeCoverUrl] ?? 0) - beforeReads, native ? 0 : 1);
        expect((localCache.dartBytes[_nativeCoverUrl] ?? 0) - beforeBytes, native ? 0 : nativeCoverBytes);
        expect(requests['/news-native-cover.png'], 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      expect(keys[0], keys[1]);
      expect(keys[0].hashCode, keys[1].hashCode);
    },
  );

  testWidgets('regenerated news cards share one static image scrim', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0036_BASELINE');
    final revision = ValueNotifier<int>(0);
    addTearDown(revision.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: revision,
            builder: (_, number, _) => SingleChildScrollView(
              child: Wrap(
                children: [
                  for (var i = 0; i < 24; i++)
                    NewsCard(
                      item: NewsItem(
                        id: '$i',
                        title: 'News $i-$number',
                        imageUrl: '',
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final scrims = find.byWidgetPredicate((widget) {
      if (widget is! DecoratedBox || widget.decoration is! BoxDecoration) {
        return false;
      }
      final gradient = (widget.decoration as BoxDecoration).gradient;
      return gradient is LinearGradient && gradient.stops?.first == 0.42;
    });
    final distinct = Set<DecoratedBox>.identity();
    for (var i = 0; i < 4; i++) {
      if (i > 0) {
        revision.value = i;
        await tester.pump();
      }
      final current = tester.widgetList<DecoratedBox>(scrims).toList();
      expect(current, hasLength(24));
      distinct.addAll(current);
      expect(
        (current.first.decoration as BoxDecoration).gradient,
        LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.88)],
          stops: const [0.42, 1],
        ),
      );
    }
    expect(distinct, hasLength(baseline ? 96 : 1));
    expect(find.text('News 0-3'), findsOneWidget);
  });

  testWidgets('viewport changes refresh standard news artwork, not the card', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0039_BASELINE');
    final oldQuality = highQualityArtwork.value;
    highQualityArtwork.value = true;
    addTearDown(() => highQualityArtwork.value = oldQuality);
    final viewport = ValueNotifier<MediaQueryData>(
      const MediaQueryData(size: Size(844, 390), devicePixelRatio: 1),
    );
    addTearDown(viewport.dispose);
    var cardBuilds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<MediaQueryData>(
            valueListenable: viewport,
            builder: (_, data, child) => MediaQuery(data: data, child: child!),
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: 250,
                child: _CountedNewsCard(
                  onBuild: () => cardBuilds++,
                  item: const NewsItem(
                    id: 'viewport',
                    title: 'News viewport',
                    imageUrl:
                        'https://fixture.invalid/news-844.0-true-coverage.png',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    int? decodeWidth() => tester
        .widget<CachedNetworkImage>(find.byType(CachedNetworkImage))
        .memCacheWidth;
    expect(cardBuilds, 1);
    expect(decodeWidth(), isNull);
    for (final width in [880.0, 960.0, 1000.0]) {
      viewport.value = viewport.value.copyWith(size: Size(width, 390));
      await tester.pump();
      expect(decodeWidth(), isNull);
    }
    expect(cardBuilds, baseline ? 4 : 1);
    highQualityArtwork.value = false;
    await tester.pump();
    expect(decodeWidth(), 1000);
    viewport.value = viewport.value.copyWith(
      size: const Size(900, 390),
      devicePixelRatio: 1.5,
    );
    await tester.pump();
    expect(cardBuilds, baseline ? 5 : 1);
    expect(decodeWidth(), 1350);
    expect(find.text('News viewport'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    imageCache
      ..clear()
      ..clearLiveImages();
  });

  for (final view in [
    (size: const Size(844, 390), dpr: 1.0, high: false),
    (size: const Size(1260, 760), dpr: 1.5, high: false),
    (size: const Size(844, 390), dpr: 1.0, high: true),
    (size: const Size(390, 844), dpr: 1.0, high: false),
  ]) {
    testWidgets('News artwork preserves cover and RTL at $view', (
      tester,
    ) async {
      final oldQuality = highQualityArtwork.value;
      highQualityArtwork.value = view.high;
      addTearDown(() => highQualityArtwork.value = oldQuality);
      tester.view.physicalSize = view.size * view.dpr;
      tester.view.devicePixelRatio = view.dpr;
      addTearDown(tester.view.reset);
      imageCache
        ..clear()
        ..clearLiveImages();
      final basename = '/news-${view.size.width}-${view.high}';
      final initial = [
        NewsItem(
          id: 'coverage',
          title: 'الخبر الأول',
          imageUrl: 'https://fixture.invalid$basename-coverage.png',
        ),
        NewsItem(
          id: 'ultrawide',
          title: 'الخبر الثاني',
          imageUrl: 'https://fixture.invalid$basename-ultrawide.png',
        ),
      ];
      final provider = _NewsSource();
      await _launch(tester, initial: initial, provider: provider);
      final first = find.widgetWithText(NewsCard, 'الخبر الأول');
      final second = find.widgetWithText(NewsCard, 'الخبر الثاني');
      Finder rawOf(Finder card) =>
          find.descendant(of: card, matching: find.byType(RawImage));
      ui.Image? imageOf(Finder card) {
        return tester
            .widgetList<RawImage>(rawOf(card))
            .map((raw) => raw.image)
            .whereType<ui.Image>()
            .firstOrNull;
      }

      await _settleArt(
        tester,
        () => imageOf(first) != null && imageOf(second) != null,
      );

      expect(findByNewsRoute, findsOneWidget);
      expect(Directionality.of(tester.element(first)), TextDirection.rtl);
      final isGrid = view.size.width > view.size.height;
      final one = tester.getRect(first);
      final two = tester.getRect(second);
      if (isGrid) {
        expect(one.center.dy, closeTo(two.center.dy, 1));
        expect(one.center.dx, greaterThan(two.center.dx));
      } else {
        expect(two.top, greaterThan(one.bottom));
      }
      final frames = [imageOf(first)!, imageOf(second)!];
      final bounds = [
        for (final f in [first, second]) tester.getSize(rawOf(f).first),
      ];
      for (var i = 0; i < frames.length; i++) {
        final frame = frames[i];
        final raw = tester.widget<RawImage>(rawOf([first, second][i]).first);
        expect(raw.fit, BoxFit.cover);
        final bytes = await tester.runAsync(
          () => frame.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        expect(bytes!.getUint32(0), i == 0 ? 0x244e9fff : 0xd77538ff);
        expect(
          bytes.getUint32(bytes.lengthInBytes - 4),
          i == 0 ? 0x244e9fff : 0xd77538ff,
        );
      }
      final oldBudget = (view.size.width * view.dpr).ceil();
      if (view.high) {
        expect(frames.first.width, _artSize.width);
        expect(frames.last.width, _wideArtSize.width);
      } else if (!isGrid) {
        expect(frames.first.width, oldBudget);
        expect(frames.last.width, oldBudget);
      } else {
        // Cover should not round below the actual box, and ultrawide media
        // keeps the original standard upper bound when height asks for more.
        expect(frames.first.width, lessThan(oldBudget));
        expect(
          frames.first.width,
          greaterThanOrEqualTo(bounds.first.width * view.dpr),
        );
        expect(
          frames.first.height,
          greaterThanOrEqualTo(bounds.first.height * view.dpr),
        );
        expect(frames.last.width, oldBudget);
      }
      expect(provider.calls, isEmpty); // existing news seed is still respected
      expect(requests['$basename-coverage.png'], 1);
      expect(requests['$basename-ultrawide.png'], 1);
      final beforeBack = requests.values.fold<int>(
        0,
        (sum, count) => sum + count,
      );
      await tester.tap(find.byType(AppBackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(findByNewsRoute, findsNothing);
      await tester.tap(find.byKey(_open));
      await tester.pump();
      await _settleArt(
        tester,
        () => imageOf(first) != null && imageOf(second) != null,
      );
      expect(
        requests.values.fold<int>(0, (sum, count) => sum + count),
        beforeBack,
      );
      expect(provider.calls, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final details in [false, true]) {
    testWidgets(
      'real compact News covers retain physical detail (details=$details)',
      (tester) async {
        const measuringStock = bool.fromEnvironment('AW_COMPACT_NEWS_STOCK');
        final oldQuality = highQualityArtwork.value;
        final oldRam = artworkUsesLowRamAndroid;
        final oldPlatform = debugDefaultTargetPlatformOverride;
        final oldVisibility =
            VisibilityDetectorController.instance.updateInterval;
        final oldMax = imageCache.maximumSize;
        final oldMaxBytes = imageCache.maximumSizeBytes;
        addTearDown(() {
          highQualityArtwork.value = oldQuality;
          configureArtworkMemoryClass(lowRamAndroid: oldRam);
          debugDefaultTargetPlatformOverride = oldPlatform;
          VisibilityDetectorController.instance.updateInterval = oldVisibility;
          imageCache
            ..maximumSize = oldMax
            ..maximumSizeBytes = oldMaxBytes
            ..clear()
            ..clearLiveImages();
          tester.view.reset();
        });
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        VisibilityDetectorController.instance.updateInterval = Duration.zero;
        tester.view.physicalSize = const Size(780, 1688);
        tester.view.devicePixelRatio = 2;
        highQualityArtwork.value = true;
        configureArtworkMemoryClass(lowRamAndroid: true);
        imageCache
          ..clear()
          ..clearLiveImages();

        const articles = [
          NewsItem(
            id: 'cover',
            title: 'خبر الغلاف',
            imageUrl: 'https://fixture.invalid/news-compact-coverage.png',
          ),
          NewsItem(
            id: 'wide',
            title: 'خبر عريض',
            imageUrl: 'https://fixture.invalid/news-compact-ultrawide.png',
          ),
        ];
        final storage = MemoryStorageService();
        final dio = Dio();
        addTearDown(() => dio.close(force: true));
        final catalog = _PreviewCatalog(articles, dio, storage);
        final homeSource = _NewsSource();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(storage),
              activeProviderProvider.overrideWithValue(homeSource),
              extensionManagerProvider.overrideWithValue([homeSource]),
              animeWitcherAccountControllerProvider.overrideWith(
                _PreviewAccount.new,
              ),
              continueWatchingProvider.overrideWith(_PreviewHistory.new),
              mangaHasOwnTabProvider.overrideWithValue(false),
              deviceProfileProvider.overrideWith(
                (_) async => const DeviceProfile(),
              ),
              homeDataProvider.overrideWith(() => _FixtureHome(articles)),
              itemSourceProvider(animeWitcherNativeProviderId)
                  .overrideWithValue(catalog),
            ],
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RepaintBoundary(
                key: _compactBoundary,
                child: details
                    ? Scaffold(
                        body: SingleChildScrollView(
                          child: DetailsAnimeNews(
                            item: MultimediaItem(
                              title: 'العنوان',
                              url: 'https://animewitcher.com/watch/compact-id',
                              provider: 'Local',
                              posterUrl: '',
                              contentType: MultimediaContentType.anime,
                            ),
                          ),
                        ),
                      )
                    : const HomeScreen(),
              ),
            ),
          ),
        );
        await tester.pump();
        final cover = find.widgetWithText(NewsCard, 'خبر الغلاف');
        final ultra = find.widgetWithText(NewsCard, 'خبر عريض');
        Finder rawOf(Finder card) =>
            find.descendant(of: card, matching: find.byType(RawImage));
        ui.Image? imageOf(Finder card) => tester
            .widgetList<RawImage>(rawOf(card))
            .map((raw) => raw.image)
            .whereType<ui.Image>()
            .firstOrNull;
        await _settleArt(
          tester,
          () => imageOf(cover) != null && imageOf(ultra) != null,
        );
        expect(
          find.byType(details ? DetailsAnimeNews : HomeScreen),
          findsOneWidget,
        );
        expect(catalog.requests, details ? [('compact-id', 0)] : isEmpty);
        expect(homeSource.calls, isEmpty);
        expect(Directionality.of(tester.element(cover)), TextDirection.rtl);
        expect(
          tester.getRect(cover).center.dx,
          greaterThan(tester.getRect(ultra).center.dx),
        );
        final box = tester.getRect(rawOf(cover).first);
        expect(box.size, const Size(200, 100));
        expect(tester.widget<RawImage>(rawOf(cover).first).fit, BoxFit.cover);

        final normal = imageOf(cover)!;
        final wide = imageOf(ultra)!;
        expect((
          normal.width,
          normal.height,
        ), measuringStock ? (1920, 1080) : (512, 288));
        expect((wide.width, wide.height), (1920, 240));
        final decodedPixels =
            normal.width * normal.height + wide.width * wide.height;
        print(
          'NEWS_COMPACT_DECODE details=$details ratio=2 '
          'first=${normal.width}x${normal.height} '
          'ultrawide=${wide.width}x${wide.height} rgbaBytes=${decodedPixels * 4}',
        );

        final path = Platform.environment['AW_COMPACT_NEWS_RASTERS'];
        if (path != null) {
          // Snapshot only the actual, fully visible cover region rendered by
          // the first card. Keep the full baseline vs candidate comparison
          // outside the fixture so the test has no file dependencies.
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(_compactBoundary),
          );
          final local = boundary.globalToLocal(box.topLeft);
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 2);
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              final width = (box.width * 2).round();
              final height = (box.height * 2).round();
              final startX = (local.dx * 2).round();
              final startY = (local.dy * 2).round();
              final stride = image.width * 4;
              final data = Uint8List(width * height * 4);
              for (var row = 0; row < height; row++) {
                final index = stride * (startY + row) + startX * 4;
                data.setRange(
                  row * width * 4,
                  (row + 1) * width * 4,
                  bytes.buffer.asUint8List(
                    bytes.offsetInBytes + index,
                    width * 4,
                  ),
                );
              }
              File('$path/compact-${details ? 'details' : 'home'}.rgba')
                  .writeAsBytesSync(data);
            } finally {
              image.dispose();
            }
          });
        }

        // Standard quality still follows the previous width-only policy.
        highQualityArtwork.value = false;
        await _settleArt(
          tester,
          () => imageOf(cover)?.width == 400 && imageOf(ultra)?.width == 400,
        );
        expect(imageOf(ultra)?.width, 400);
        highQualityArtwork.value = true;
        await _settleArt(
          tester,
          () =>
              imageOf(cover)?.width == (measuringStock ? 1920 : 512) &&
              imageOf(ultra)?.width == 1920,
        );
        if (details) {
          tester.view.physicalSize = const Size(1266, 585);
          tester.view.devicePixelRatio = 1.5;
          await tester.pump();
          await _settleArt(
            tester,
            () =>
                imageOf(cover)?.width == (measuringStock ? 1920 : 384) &&
                imageOf(ultra)?.width == (measuringStock ? 1920 : 1536),
          );
          final rotated = imageOf(cover)!;
          final rotatedWide = imageOf(ultra)!;
          expect(rotated.height, measuringStock ? 1080 : 216);
          expect(
            rotatedWide.height,
            greaterThanOrEqualTo(
              math.min(
                240,
                (tester.getSize(rawOf(ultra).first).height * 1.5).ceil(),
              ),
            ),
          );
          expect(tester.getSize(rawOf(cover).first), const Size(200, 100));
          print(
            'NEWS_COMPACT_ROTATE width=${rotated.width}x${rotated.height} '
            'ultrawide=${rotatedWide.width}x${rotatedWide.height}',
          );
        }

        // A regular-memory handset still sees the original High definition.
        configureArtworkMemoryClass(lowRamAndroid: false);
        highQualityArtwork.value = false;
        await tester.pump();
        highQualityArtwork.value = true;
        await _settleArt(
          tester,
          () => imageOf(cover)?.width == 1920 && imageOf(ultra)?.width == 1920,
        );
        expect(imageOf(ultra)?.width, 1920);
        expect(requests['/news-compact-coverage.png'], 1);
        expect(requests['/news-compact-ultrawide.png'], 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
