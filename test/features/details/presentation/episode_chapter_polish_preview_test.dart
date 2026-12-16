import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/adult_content_warning.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_search.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_controller.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_details_state.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_loading_row.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _surface = ValueKey('episode-chapter-polish-visuals');
const _artwork = 'https://example.test/fixture-art.jpg';

class _Library extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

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
  Future<List<DownloadItem>> build() async => const <DownloadItem>[];
}

class _OfflineArtwork extends ArtworkFallbackService {
  _OfflineArtwork() : super(Dio(), MemoryStorageService());

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) async => (cover: null, banner: null);
}

class _MangaDetails extends MangaDetailsController {
  _MangaDetails(this.item, {this.pending});
  final MultimediaItem item;
  final Future<void>? pending;

  List<MangaChapter> get _chapters => [
    for (var n = 1; n <= 81; n++)
      MangaChapter(
        id: '$n',
        mangaId: 'fixture',
        url: 'https://example.test/chapter/$n',
        name: 'الفصل $n',
        number: n.toDouble(),
      ),
  ];

  @override
  MangaDetailsState build(String itemUrl) => MangaDetailsState(
    item: item,
    details: AsyncData(item),
    chapters: pending == null ? AsyncData(_chapters) : const AsyncLoading(),
  );

  @override
  Future<void> load(MultimediaItem item) async {}

  @override
  Future<void> loadChaptersOnDemand({bool forceReload = false}) async {
    if (pending case final gate?) {
      await gate;
      if (ref.mounted) state = state.copyWith(chapters: AsyncData(_chapters));
    }
  }
}

class _WarningDetails extends DetailsController {
  _WarningDetails(this.item);
  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    item: item,
    details: AsyncData(item),
    cast: const AsyncData(<Actor>[]),
    trailers: const AsyncData(<Trailer>[]),
    related: const AsyncData(<MultimediaItem>[]),
    recommendations: const AsyncData(<MultimediaItem>[]),
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}
}

Future<void> _fixture(
  WidgetTester tester, {
  required Widget page,
  required List<Override> overrides,
  Size size = const Size(428, 926),
  TargetPlatform platform = TargetPlatform.iOS,
}) async {
  final safeArea = size.width < 600
      ? const FakeViewPadding(top: 47, bottom: 34)
      : const FakeViewPadding();
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1
    ..viewPadding = safeArea
    ..padding = safeArea;
  addTearDown(tester.view.reset);
  final cache = Directory.systemTemp.createTempSync('episode-polish-capture-');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
  messenger.setMockMethodCallHandler(secure, (_) async => null);
  addTearDown(() {
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(secure, null);
    cache.deleteSync(recursive: true);
  });
  await tester.runAsync(loadArabicSurfaceFonts);
  final image = (await tester.runAsync(() async {
    final bytes = await rootBundle.load('assets/images/anime4k_sample.jpg');
    final codec = await ui.instantiateImageCodec(bytes.buffer.asUint8List());
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }))!;
  for (final width in <int?>[null, 128, 192, 256, 448, 576, 1408]) {
    final key = await ResizeImage.resizeIfNeeded(
      width,
      null,
      const CachedNetworkImageProvider(_artwork),
    ).obtainKey(ImageConfiguration.empty);
    imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: image.clone())),
      ),
    );
    addTearDown(() => imageCache.evict(key));
  }
  image.dispose();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        libraryProvider.overrideWith(_Library.new),
        downloadsProvider.overrideWith(_Downloads.new),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
        artworkFallbackServiceProvider.overrideWithValue(_OfflineArtwork()),
        ...overrides,
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
            .copyWith(platform: platform),
        builder: (_, child) => RepaintBoundary(key: _surface, child: child!),
        home: page,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('phone manga opens the circular chapter search on Details', (
    tester,
  ) async {
    final item = MultimediaItem(
      title: 'رحلة إلى البحر',
      url: 'https://example.test/manga',
      posterUrl: _artwork,
      bannerUrl: _artwork,
      description:
          'تبدأ رحلة جديدة إلى البحر، ويكتشف الأصدقاء سر المدينة القديمة.',
      year: 2018,
      tags: const ['خيال', 'مغامرات'],
      contentType: MultimediaContentType.manga,
      syncData: const {'mangaId': 'fixture'},
    );
    await _fixture(
      tester,
      page: MangaDetailsScreen(
        item: item,
        onOpenChapter: (_) {},
        onDownloadChapter: (_) {},
      ),
      overrides: [
        mangaDetailsControllerProvider(item.url)
            .overrideWith(() => _MangaDetails(item)),
      ],
    );
    final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .26);
    await tester.pumpAndSettle();
    await tester.tap(toggle.hitTestable());
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(toggle), alignment: .20);
    await tester.pumpAndSettle();
    final roundSearch = find.byType(EpisodeSearchButton);
    final field = find.byKey(const ValueKey('manga-chapter-go-to'));
    expect(roundSearch.hitTestable(), findsOneWidget);
    expect(field, findsNothing);
    expect(find.text('كل الفصول'), findsNothing);
    final collapsed = tester.getSize(roundSearch);
    expect(collapsed.width, closeTo(collapsed.height, 1));
    expect(collapsed.width, greaterThanOrEqualTo(44));
    await captureArabicSurface(tester, _surface, 'manga-chapter-toolbar-ar');

    await tester.tap(roundSearch.hitTestable());
    await tester.pumpAndSettle();
    expect(field.hitTestable(), findsOneWidget);
    expect(tester.getSize(field).width, greaterThan(collapsed.width));
    await captureArabicSurface(
      tester,
      _surface,
      'manga-chapter-search-expanded-ar',
    );
    await tester.enterText(field, '١٢');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('manga-chapter-row-12')), findsOneWidget);
    expect(find.byKey(const ValueKey('manga-chapter-row-13')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (label, size, platform) in [
    ('phone', const Size(428, 926), TargetPlatform.iOS),
    ('desktop', const Size(1280, 900), TargetPlatform.linux),
  ]) {
    testWidgets(
      '$label manga renders chapter loading in the real Arabic route',
      (tester) async {
        final item = MultimediaItem(
          title: 'رحلة إلى البحر',
          url: 'https://example.test/manga-pending',
          posterUrl: _artwork,
          bannerUrl: _artwork,
          description:
              'تبدأ رحلة جديدة إلى البحر، ويكتشف الأصدقاء سر المدينة القديمة.',
          tags: const ['خيال', 'مغامرات'],
          contentType: MultimediaContentType.manga,
          syncData: const {'mangaId': 'fixture'},
        );
        final response = Completer<void>();
        await _fixture(
          tester,
          page: MangaDetailsScreen(item: item),
          size: size,
          platform: platform,
          overrides: [
            mangaDetailsControllerProvider(
              item.url,
            ).overrideWith(() => _MangaDetails(item, pending: response.future)),
          ],
        );
        final toggle = find.byKey(const ValueKey('manga-chapters-toggle'));
        final skeleton = find.byType(MangaChapterLoadingRow);
        final search = find.byType(EpisodeSearchButton);
        final field = find.byKey(const ValueKey('manga-chapter-go-to'));

        await Scrollable.ensureVisible(tester.element(toggle), alignment: .20);
        await tester.pumpAndSettle();
        expect(skeleton, findsNothing);
        await tester.tap(toggle.hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        await Scrollable.ensureVisible(tester.element(toggle), alignment: .18);
        await tester.pump(const Duration(milliseconds: 90));
        expect(
          skeleton.hitTestable(),
          findsNothing,
          reason: 'skeleton markings must never intercept input',
        );
        expect(skeleton, findsWidgets);
        expect(search.hitTestable(), findsOneWidget);
        expect(tester.getSize(search), const Size.square(44));
        await captureArabicSurface(
          tester,
          _surface,
          'manga-chapters-loading-$label-ar',
        );

        if (label == 'phone') {
          await tester.tap(search.hitTestable());
          await tester.pump(const Duration(milliseconds: 30));
          await tester.pump(const Duration(milliseconds: 80));
          expect(field.hitTestable(), findsOneWidget);
          expect(tester.getSize(search).width, greaterThan(44));
          await captureArabicSurface(
            tester,
            _surface,
            'manga-chapters-loading-search-phone-ar',
          );
          await tester.enterText(field, '١٢');
        }

        response.complete();
        await tester.pumpAndSettle();
        expect(skeleton, findsNothing);
        if (label == 'phone') {
          expect(tester.widget<TextField>(field).controller!.text, '١٢');
          expect(
            find.byKey(const ValueKey('manga-chapter-row-12')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('manga-chapter-row-13')),
            findsNothing,
          );
          await captureArabicSurface(
            tester,
            _surface,
            'manga-chapters-ready-phone-ar',
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('adult notice stays above the phone episode catalogue', (
    tester,
  ) async {
    final item = MultimediaItem(
      title: 'رحلة إلى البحر',
      url: 'https://example.test/warning',
      posterUrl: _artwork,
      bannerUrl: _artwork,
      description:
          'تبدأ رحلة جديدة إلى البحر، ويكتشف الأصدقاء سر المدينة القديمة.',
      contentType: MultimediaContentType.anime,
      contentRating: '+17',
      tags: const ['خيال', 'مغامرات'],
    );
    await _fixture(
      tester,
      page: DetailsScreen(item: item),
      overrides: [
        detailsControllerProvider(item.url)
            .overrideWith(() => _WarningDetails(item)),
      ],
    );
    final banner = find.byKey(kAdultContentWarningKey);
    await Scrollable.ensureVisible(tester.element(banner), alignment: .43);
    await tester.pumpAndSettle();
    expect(banner.hitTestable(), findsOneWidget);
    final episodes = find.byKey(const ValueKey('details-episodes-toggle'));
    expect(
      tester.getBottomLeft(banner).dy,
      lessThan(tester.getTopLeft(episodes).dy),
    );
    await captureArabicSurface(tester, _surface, 'details-adult-warning-ar');
    expect(tester.takeException(), isNull);
  });
}
