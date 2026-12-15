import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';

const _route = 'local://hero-artwork-fixture';
const _item = 'عمل عربي في الاختبار';
const _cover = 'https://fixture.invalid/c14-hero-cover.png';
const _banner = 'https://fixture.invalid/c14-hero-banner.png';
const _viewer = 'https://fixture.invalid/c14-hero-viewer-old.png';
const _brokenViewer = 'https://fixture.invalid/c516-corrupt-full.png';
const _brokenPreview = 'https://fixture.invalid/c522-corrupt-thumb.png';
const _largeViewer = 'https://fixture.invalid/c523-unscaled-full.png';
const _background = Color(0xff365aa4);
const _foreground = Color(0xffb75c27);
const _revised = Color(0xff298443);
const _posterKey = ValueKey<String>('details-hero-poster');

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Library extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  void refreshOtherTitles() =>
      state = LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  @override
  bool isFavorite(String url, {String? providerId}) => false;

  @override
  LibraryCategory? itemCategory(
    String url, {
    String? providerId,
    bool manga = false,
  }) => null;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _Details extends DetailsController {
  _Details(this.initial);
  final MultimediaItem initial;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(initial),
    episodes: AsyncData(initial.episodes!),
    cast: const AsyncData(<Actor>[]),
    trailers: const AsyncData(<Trailer>[]),
    related: const AsyncData(<MultimediaItem>[]),
    recommendations: const AsyncData(<MultimediaItem>[]),
    seasonMap: {1: initial.episodes!},
    item: initial,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );
  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}
  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {}

  void publishArtwork(MultimediaItem item) =>
      state = state.copyWith(item: item, details: AsyncData(item));
}

Future<Uint8List> _png(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..drawColor(color, ui.BlendMode.src);
  // A visible second band catches unexpected crop or geometry changes.
  canvas.drawRect(
    Rect.fromLTWH(0, height * .75, width.toDouble(), height * .25),
    ui.Paint()..color = color.withValues(red: color.r / 2),
  );
  final picture = recorder.endRecording();
  final pixels = picture.toImageSync(width, height);
  picture.dispose();
  try {
    final rgba = (await pixels.toByteData(format: ui.ImageByteFormat.png))!;
    return rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes);
  } finally {
    pixels.dispose();
  }
}

class _PreparedImages extends BaseCacheManager {
  _PreparedImages(this.files);
  final Map<String, package_file.File> files;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    final image = files[url];
    if (image == null) throw StateError('unlisted fixture image');
    yield FileInfo(image, FileSource.Cache, DateTime.utc(2099), url);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform previousPaths;
  late BaseCacheManager previousManager;
  late _PreparedImages imageFiles;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('details-poster-viewer-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    previousManager = CachedNetworkImageProvider.defaultCacheManager;
    const paths = LocalFileSystem();
    final data = <String, Uint8List>{
      _cover: await _png(400, 600, _foreground),
      _banner: await _png(1200, 620, _background),
      _viewer: await _png(400, 600, _foreground),
      _largeViewer: await _png(640, 960, _revised),
      _brokenViewer: Uint8List.fromList([0, 1, 2, 3]),
      _brokenPreview: Uint8List.fromList([0, 1, 2, 3]),
    };
    imageFiles = _PreparedImages({
      for (final (index, entry) in data.entries.indexed)
        entry.key: await paths
            .file('${directory.path}/fixture-$index.png')
            .writeAsBytes(entry.value, flush: true),
    });
    for (final url in [_cover, _banner, _brokenPreview]) {
      await posterCacheManager.putFile(
        url,
        data[url]!,
        fileExtension: 'png',
        maxAge: const Duration(hours: 1),
      );
    }
  });

  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = previousManager;
    PathProviderPlatform.instance = previousPaths;
    // The viewer's cache is a pure fixture stream with no requests or database.
    // Wait for the hero cache, then remove only this test's files.
    await posterCacheManager.dispose().timeout(
      const Duration(seconds: 4),
      onTimeout: () {},
    );
    await directory.delete(recursive: true);
  });
  Future<void> mountViewer(
    WidgetTester t, {
    String preview = _cover,
    String full = _viewer,
    Size size = const Size(390, 844),
    EdgeInsets safePadding = EdgeInsets.zero,
    String banner = _banner,
    bool open = true,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    CachedNetworkImageProvider.defaultCacheManager = imageFiles;
    addTearDown(
      () => CachedNetworkImageProvider.defaultCacheManager = previousManager,
    );
    final oldQuality = highQualityArtwork.value;
    final oldFallback = artworkFallbackEnabled.value;
    highQualityArtwork.value = false;
    artworkFallbackEnabled.value = false;
    imageCache
      ..clear()
      ..clearLiveImages();
    const secure = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(secure, (_) async => null);
    addTearDown(() {
      highQualityArtwork.value = oldQuality;
      artworkFallbackEnabled.value = oldFallback;
      imageCache
        ..clear()
        ..clearLiveImages();
      messenger.setMockMethodCallHandler(secure, null);
    });
    final source = MultimediaItem(
      title: _item,
      url: _route,
      posterUrl: preview,
      fullPosterUrl: full,
      bannerUrl: banner,
      contentType: MultimediaContentType.anime,
      provider: 'Local',
      episodes: const [],
    );
    final scope = ProviderContainer(
      overrides: [
        detailsControllerProvider(_route).overrideWith(() => _Details(source)),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        libraryProvider.overrideWith(_Library.new),
        downloadsProvider.overrideWith(_Downloads.new),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
      ],
    );
    addTearDown(scope.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(padding: safePadding, viewPadding: safePadding),
            child: child!,
          ),
          home: DetailsScreen(item: source),
        ),
      ),
    );
    if (preview.isEmpty) {
      // A deliberately posterless hero can keep its own loading shimmer.
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
    } else {
      await t.pumpAndSettle();
    }
    if (open) {
      expect(find.byKey(_posterKey).hitTestable(), findsOneWidget);
      await t.tap(find.byKey(_posterKey).hitTestable());
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
    }
  }

  final viewer = find.byType(InteractiveViewer);
  Finder displayedImage(int width, int height) => find.descendant(
    of: viewer,
    matching: find.byWidgetPredicate(
      (w) =>
          w is RawImage && w.image?.width == width && w.image?.height == height,
    ),
  );

  Future<void> waitViewer(WidgetTester t, Finder expected) async {
    for (var i = 0; i < 80 && expected.evaluate().isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump(const Duration(milliseconds: 24));
    }
    // Account for the image widget's placeholder and result cross-fade.
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(expected, findsOneWidget);
  }

  testWidgets(
    'C516 a corrupt full-size anime poster retains the decoded catalogue preview',
    (t) async {
      await mountViewer(t, full: _brokenViewer);
      final proof = displayedImage(400, 600);
      await waitViewer(t, proof);
      final actual = t.widget<RawImage>(proof).image!;
      final rgba = await t.runAsync(
        () async => (await actual.toByteData())!.getUint32(0),
      );
      expect(rgba, 0xb75c27ff);
      expect(find.text('تعذر تحميل الصورة'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C517 a persisted placeholder in full-size artwork still opens a valid anime poster',
    (t) async {
      await mountViewer(t, full: ' none ');
      await waitViewer(t, displayedImage(400, 600));
      expect(viewer, findsOneWidget);
    },
  );

  testWidgets(
    'C519 the fullscreen anime viewer exposes a visible padded Arabic close control',
    (t) async {
      await mountViewer(t);
      final close = find.byTooltip('إغلاق الصورة');
      expect(close.hitTestable(), findsOneWidget);
      expect(t.getSize(close).shortestSide, greaterThanOrEqualTo(44));
      await t.tap(close.hitTestable());
      await t.pumpAndSettle();
      expect(viewer, findsNothing);
      expect(find.byKey(_posterKey).hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'C520 the RTL close action stays inside the landscape safe area',
    (t) async {
      await mountViewer(
        t,
        size: const Size(760, 420),
        safePadding: const EdgeInsets.fromLTRB(42, 34, 30, 20),
      );
      final close = find.byTooltip('إغلاق الصورة');
      expect(close.hitTestable(), findsOneWidget);
      final rect = t.getRect(close);
      expect(rect.left, greaterThanOrEqualTo(42));
      expect(rect.top, greaterThanOrEqualTo(34));
      expect(
        rect.right,
        lessThan(150),
        reason: 'top end is the left edge in Arabic',
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C521 a two-finger pinch keeps the viewer open and scales the actual artwork transform',
    (t) async {
      await mountViewer(t);
      await waitViewer(t, displayedImage(400, 600));
      final middle = t.getCenter(viewer);
      final first = await t.startGesture(
        middle - const Offset(20, 0),
        pointer: 1,
      );
      final second = await t.startGesture(
        middle + const Offset(20, 0),
        pointer: 2,
      );
      await first.moveTo(middle - const Offset(36, 0));
      await second.moveTo(middle + const Offset(42, 0));
      await t.pump();
      await first.moveTo(middle - const Offset(75, 0));
      await second.moveTo(middle + const Offset(80, 0));
      await t.pump();
      final zoomed = find.descendant(
        of: viewer,
        matching: find.byWidgetPredicate(
          (w) => w is Transform && w.transform.getMaxScaleOnAxis() > 1.15,
        ),
      );
      expect(zoomed, findsWidgets);
      await first.up();
      await second.up();
      await t.pumpAndSettle();
      expect(viewer, findsOneWidget);
    },
  );

  testWidgets(
    'C522 two broken viewer images leave plain readable error copy and an available close action',
    (t) async {
      await mountViewer(t, full: _brokenViewer, preview: _brokenPreview);
      await waitViewer(t, find.text('تعذر تحميل الصورة'));
      expect(find.byIcon(Icons.broken_image_outlined), findsWidgets);
      expect(find.byTooltip('إغلاق الصورة').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C523 a valid full poster still truly decodes at its own size with catalog HD off',
    (t) async {
      await mountViewer(t, full: _largeViewer);
      expect(highQualityArtwork.value, isFalse);
      await waitViewer(t, displayedImage(640, 960));
      expect(displayedImage(400, 600), findsNothing);
    },
  );

  testWidgets(
    'C524 having neither prepared image does not push an unusable viewer route',
    (t) async {
      await mountViewer(
        t,
        full: ' none ',
        preview: '',
        banner: '',
        open: false,
      );
      t
          .widget<DetailsDesktopHero>(find.byType(DetailsDesktopHero))
          .onPosterTap
          ?.call();
      await t.pump(const Duration(milliseconds: 220));
      expect(viewer, findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'C525 repeated current poster activation opens only one viewer even before the next layout frame',
    (t) async {
      await mountViewer(t, open: false);
      final action = t
          .widget<DetailsDesktopHero>(find.byType(DetailsDesktopHero))
          .onPosterTap!;
      action();
      action();
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      expect(
        find.byType(InteractiveViewer, skipOffstage: false),
        findsOneWidget,
      );
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byKey(_posterKey).hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'C526 tapping the fullscreen bitmap still dismisses it without changing title',
    (t) async {
      await mountViewer(t);
      await waitViewer(t, displayedImage(400, 600));
      await t.tapAt(t.getCenter(viewer));
      await t.pumpAndSettle();
      expect(viewer, findsNothing);
      expect(find.text(_item), findsWidgets);
    },
  );
}
