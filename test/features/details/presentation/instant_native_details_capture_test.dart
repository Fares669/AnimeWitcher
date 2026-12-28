import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';

const _viewport = Size(430, 932);
const _cardKey = ValueKey('instant-native-fixture-card');
const _frame = ValueKey('instant-native-details-frame');
const _preview = ValueKey('anime-quick-preview');
const _openDetails = ValueKey('quick-preview-open-details');
const _url = 'https://animewitcher.com/watch/instant-fixture';
const _poster = 'https://artwork.fixture.invalid/instant-fixture-poster.jpg';
const _banner = 'https://artwork.fixture.invalid/instant-fixture-banner.jpg';
const _title = 'Fullmetal Alchemist: Brotherhood';
const _story =
    'يسعى الأخوان إدوارد وألفونس لاستعادة ما فقداه، في رحلة تكشف أسرار '
    'الخيمياء وتضع صداقتهما وشجاعتهما أمام اختبارات لا يتوقعانها.';

MultimediaItem _card() => MultimediaItem(
  title: _title,
  url: _url,
  posterUrl: _poster,
  provider: animeWitcherNativeProviderId,
  contentType: MultimediaContentType.anime,
  catalogType: 'مسلسل',
);

// Synthetic display metadata paired with the app's bundled artwork sample.
// Nothing in this fixture represents a live catalogue or a real account.
MultimediaItem _seed() => _card().copyWith(
  bannerUrl: _banner,
  description: _story,
  year: 2009,
  status: ShowStatus.completed,
  duration: 24,
  contentRating: '+17',
  tags: const ['أكشن', 'مغامرات', 'خيال'],
  score: 9.21,
  syncData: const {
    'awState': 'مكتمل',
    'awSeason': 'ربيع',
    'awEpisodes': '64',
    'awAge': '+17',
    'awScore': '9.21',
    'malId': '5114',
    'awMalScore': '9.12',
  },
);

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

final class _ArtReads implements cache.FileSystem {
  _ArtReads(this.delegate);
  final cache.FileSystem delegate;
  final opened = <String>[];

  @override
  Future<fs.File> createFile(String name) {
    opened.add(name);
    return delegate.createFile(name);
  }
}

final class _Storage extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];
  @override
  int getPosition(String url) => 0;
  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      const {};
}

final class _EmptyDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

final class _EmptyHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

final class _EmptyContinue extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
}

final class _EmptyLibrary extends Library {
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

final class _GuestAccount extends AnimeWitcherAccountService {
  _GuestAccount(_Storage storage, Dio dio)
    : super(
        storage: storage,
        secureStorage: SecureTokenStorage(storage),
        firestore: FirestoreRestClient(dio: dio),
      );

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async => const AnimeWitcherCommentPage(
    items: <AnimeWitcherComment>[],
    cursor: null,
    hasMore: false,
  );
}

final class _GuestController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _Manager extends ExtensionManager {
  _Manager(this.source);
  final AnimeWitcherProvider source;

  @override
  List<AnimeWitcherProvider> build() => [source];
}

/// Hold the source boundary, not the Details controller. The real controller,
/// route, card gesture, poster pipeline and detail widgets all still execute.
final class _HeldNative extends AnimeWitcherNativeProvider {
  _HeldNative(
    Dio dio,
    _Storage storage, {
    required this.warm,
    bool pendingWarmup = false,
  }) : pending = pendingWarmup ? Completer<MultimediaItem?>() : null,
       super(dio, SettingsRepository(storage));

  final bool warm;
  final Completer<MultimediaItem?>? pending;
  final full = Completer<MultimediaItem>();
  int fullCalls = 0;
  int seedCalls = 0;

  @override
  MultimediaItem? cachedDetailsSeed(MultimediaItem item) =>
      warm && item.url == _url ? _seed() : null;

  @override
  Future<MultimediaItem?>? pendingDetailsSeed(MultimediaItem item) =>
      item.url == _url ? pending?.future : null;

  @override
  Future<MultimediaItem?> loadDetailsSeed(MultimediaItem item) async {
    seedCalls++;
    return cachedDetailsSeed(item);
  }

  @override
  Future<void> prefetchDetailsSeeds(Iterable<MultimediaItem> items) async {}

  @override
  Future<MultimediaItem> getDetails(String url) {
    expect(url, _url);
    fullCalls++;
    return full.future;
  }

  @override
  Future<List<Trailer>> getTrailers(String url) async => const [];

  @override
  Future<NextAiring?> getNextAiring(String url) async => null;

  @override
  Future<List<Actor>> getCast(String url) async => const [];

  @override
  Future<List<MultimediaItem>?> getNativeFranchiseWorks(String url) async =>
      const [];

  @override
  Future<SimilarAnimePage> getRecommendationsPage(
    String url, {
    bool includeAll = false,
  }) async => const SimilarAnimePage(items: []);

  @override
  Future<List<Episode>> getEpisodes(String url) async => const [];
}

Future<void> _frames(WidgetTester tester, [int frames = 40]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Finder _artwork(String url) => find.byWidgetPredicate(
  (widget) => widget is FallbackPosterImage && widget.imageUrl == url,
);

Future<void> _waitForArtwork(WidgetTester tester, String url) async {
  final decoded = find.descendant(
    of: _artwork(url),
    matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
  );
  for (var i = 0; i < 100 && decoded.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(decoded, findsWidgets, reason: 'The local artwork fixture must paint');
  await _frames(tester, 8);
}

Future<void> _capture(
  WidgetTester tester,
  String? path,
  String filename,
) async {
  if (path == null || path.isEmpty) return;
  final directory = Directory(path)..createSync(recursive: true);
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${directory.path}/$filename.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

typedef _Harness = ({
  ProviderContainer container,
  _HeldNative source,
  List<String> unexpectedRequests,
});

Future<_Harness> _openShelf(
  WidgetTester tester, {
  required bool warm,
  required String bannerFile,
  bool pendingWarmup = false,
}) async {
  tester.view.physicalSize = _viewport;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  final oldArtworkFallback = artworkFallbackEnabled.value;
  final oldReachability = malArtworkUnreachable.value;
  final oldQuality = highQualityArtwork.value;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  highQualityArtwork.value = false;
  imageCache
    ..clear()
    ..clearLiveImages();
  final originalFiles = posterCacheManager.store.fileSystem;
  final artworkReads = _ArtReads(originalFiles);
  posterCacheManager.store.fileSystem = artworkReads;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
    artworkFallbackEnabled.value = oldArtworkFallback;
    malArtworkUnreachable.value = oldReachability;
    highQualityArtwork.value = oldQuality;
    posterCacheManager.store.fileSystem = originalFiles;
    imageCache
      ..clear()
      ..clearLiveImages();
  });
  final storage = _Storage();
  final unexpectedRequests = <String>[];
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        unexpectedRequests.add(options.path);
        handler.reject(DioException(requestOptions: options));
      },
    ),
  );
  final source = _HeldNative(
    dio,
    storage,
    warm: warm,
    pendingWarmup: pendingWarmup,
  );
  final account = _GuestAccount(storage, dio);
  final card = _card();
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      dioClientProvider.overrideWithValue(dio),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      animeWitcherAccountControllerProvider.overrideWith(_GuestController.new),
      activeProviderProvider.overrideWithValue(source),
      extensionManagerProvider.overrideWith(() => _Manager(source)),
      downloadsProvider.overrideWith(_EmptyDownloads.new),
      watchHistoryProvider.overrideWith(_EmptyHistory.new),
      continueWatchingProvider.overrideWith(_EmptyContinue.new),
      libraryProvider.overrideWith(_EmptyLibrary.new),
      logicalDownloadStoreV2Provider.overrideWithValue(
        InMemoryLogicalDownloadStoreV2(),
      ),
    ],
  );
  addTearDown(() {
    container.dispose();
    dio.close(force: true);
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
        builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
        home: Scaffold(
          appBar: AppBar(title: const Text('الرئيسية')),
          body: Builder(
            builder: (context) => ListView(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
              children: [
                Text(
                  'أنميات تستحق المشاهدة',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: MultimediaCard.fromItem(
                    key: _cardKey,
                    item: card,
                    heroTag: _cardKey.value,
                    onTap: () => unawaited(card.openDetails(context)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await _waitForArtwork(tester, _poster);
  await _frames(tester);
  expect(source.fullCalls, 0);
  // The banner URL is present in the warm metadata, but the actual mounted
  // list uses only its poster. It must not resolve a hidden banner image.
  if (warm) {
    expect(source.cachedDetailsSeed(card)?.bannerUrl, _banner);
  }
  expect(_artwork(_banner), findsNothing);
  expect(artworkReads.opened, isNot(contains(bannerFile)));
  expect(unexpectedRequests, isEmpty);
  return (
    container: container,
    source: source,
    unexpectedRequests: unexpectedRequests,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final capturePath = Platform.environment['AW_INSTANT_CAPTURE_DIR'];
  late Directory artDirectory;
  late PathProviderPlatform originalPaths;
  late String bannerFile;
  setUpAll(() async {
    artDirectory = await Directory.systemTemp.createTemp('instant-details-art-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(artDirectory.path);
    await posterCacheManager.config.repo.open();
    await posterCacheManager.config.repo.close();
    await posterCacheManager.config.fileSystem.createFile('initialization');
    final artwork = await File('assets/images/anime4k_sample.jpg').readAsBytes();
    for (final url in [_poster, _banner]) {
      await posterCacheManager.putFile(
        url,
        artwork,
        fileExtension: 'jpg',
        maxAge: const Duration(hours: 1),
      );
    }
    final cached = await posterCacheManager.getFileFromCache(_banner);
    bannerFile = cached!.file.path.split(Platform.pathSeparator).last;
    if (capturePath != null && capturePath.isNotEmpty) {
      final fonts = FontLoader(AppTheme.appFontFamily);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        fonts.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await fonts.load();
      final icons = FontLoader('MaterialIcons');
      icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
  });
  tearDownAll(() async {
    await posterCacheManager.dispose();
    PathProviderPlatform.instance = originalPaths;
    await artDirectory.delete(recursive: true);
  });

  testWidgets('cold native card opens its actual hero before the source responds', (
    tester,
  ) async {
    final fixture = await _openShelf(
      tester,
      warm: false,
      bannerFile: bannerFile,
    );
    await tester.tap(find.byKey(_cardKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(DetailsDesktopHero, skipOffstage: false), findsOneWidget);
    await _frames(tester);
    expect(find.byType(DetailsScreen), findsOneWidget);
    expect(find.byType(DetailsDesktopHero), findsOneWidget);
    expect(find.text(_title), findsWidgets);
    expect(find.byKey(const ValueKey('details-story-loading')), findsWidgets);
    final details = detailsControllerProvider(_url);
    expect(fixture.container.read(details).basicDetailsResolved, isFalse);
    expect(fixture.source.fullCalls, 1);
    fixture.source.full.complete(_seed());
    await _frames(tester);
    expect(fixture.container.read(details).basicDetailsResolved, isTrue);
    expect(find.text(_story), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('warm native card shows story, score and banner before full response', (
    tester,
  ) async {
    final fixture = await _openShelf(
      tester,
      warm: true,
      bannerFile: bannerFile,
    );
    await tester.tap(find.byKey(_cardKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(DetailsDesktopHero, skipOffstage: false), findsOneWidget);
    expect(find.text(_story, skipOffstage: false), findsWidgets);
    expect(find.text('9.21', skipOffstage: false), findsWidgets);
    await _frames(tester);
    expect(find.text(_story), findsWidgets);
    expect(find.text('9.21'), findsWidgets);
    expect(find.text('9.12'), findsWidgets);
    await _waitForArtwork(tester, _banner);
    expect(
      fixture.container.read(detailsControllerProvider(_url)).basicDetailsResolved,
      isFalse,
    );
    expect(fixture.source.fullCalls, 1);
    expect(fixture.source.full.isCompleted, isFalse);
    expect(tester.takeException(), isNull);
    await _capture(tester, capturePath, 'instant-native-details');
    fixture.source.full.complete(_seed());
    await _frames(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final seedFirst in [true, false]) {
    testWidgets(
      'an in-flight warmup cannot delay or overwrite authoritative details (seedFirst=$seedFirst)',
      (tester) async {
        final fixture = await _openShelf(
          tester,
          warm: false,
          bannerFile: bannerFile,
          pendingWarmup: true,
        );
        await tester.tap(find.byKey(_cardKey));
        await _frames(tester);
        final details = detailsControllerProvider(_url);
        final source = fixture.source;
        expect(find.byType(DetailsDesktopHero), findsOneWidget);
        expect(source.fullCalls, 1);
        expect(fixture.container.read(details).basicDetailsResolved, isFalse);
        if (seedFirst) {
          source.pending!.complete(_seed());
          await _frames(tester);
          expect(find.text(_story), findsWidgets);
          expect(find.text('9.21'), findsWidgets);
          expect(fixture.container.read(details).basicDetailsResolved, isFalse);
        }

        const authoritativeStory = 'القصة المؤكدة من مصدر التفاصيل الكامل.';
        source.full.complete(_seed().copyWith(description: authoritativeStory));
        await _frames(tester);
        expect(fixture.container.read(details).basicDetailsResolved, isTrue);
        expect(find.text(authoritativeStory), findsWidgets);
        if (!seedFirst) {
          source.pending!.complete(_seed());
          await _frames(tester);
          expect(find.text(authoritativeStory), findsWidgets);
          expect(find.text(_story), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('long press on the shared card paints preview without full Details', (
    tester,
  ) async {
    final fixture = await _openShelf(
      tester,
      warm: true,
      bannerFile: bannerFile,
    );
    await tester.longPress(find.byKey(_cardKey));
    await _frames(tester);
    expect(find.byKey(_preview), findsOneWidget);
    expect(find.byType(DetailsScreen), findsNothing);
    expect(fixture.source.fullCalls, 0);
    expect(find.text(_title), findsWidgets);
    expect(find.text(_story), findsWidgets);
    await _waitForArtwork(tester, _banner);
    expect(tester.takeException(), isNull);
    await _capture(tester, capturePath, 'native-long-press-preview');
    final openDetails = find.byKey(_openDetails);
    await tester.ensureVisible(openDetails);
    await _frames(tester, 8);
    expect(openDetails.hitTestable(), findsOneWidget);
    await tester.tap(openDetails);
    await _frames(tester);
    expect(find.byType(DetailsDesktopHero), findsOneWidget);
    expect(fixture.source.fullCalls, 1);
    fixture.source.full.complete(_seed());
    await _frames(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
