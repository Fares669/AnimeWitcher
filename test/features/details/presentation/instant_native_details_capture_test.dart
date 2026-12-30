import 'dart:async';
import 'dart:convert';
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
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:octo_image/octo_image.dart';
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
import 'package:animewitcher/features/details/presentation/widgets/anime_information_section.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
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
const _previewSummary = ValueKey('quick-preview-summary');
const _previewArtwork = ValueKey('quick-preview-artwork');
const _previewBlankArtwork = ValueKey('quick-preview-blank-artwork');
const _previewTitle = ValueKey('quick-preview-title');
const _previewSynopsis = ValueKey('quick-preview-synopsis');
const _previewMorph = ValueKey('card-flight-preview-morph');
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

MultimediaItem _completeInfo() {
  final seed = _seed();
  return seed.copyWith(
    source: 'مانجا',
    syncData: {
      ...?seed.syncData,
      'awSource': 'مانجا',
      'awStartDate': '2009-04-05',
      'awEndDate': '2010-07-04',
      'awStudio': 'Bones',
      'awEnglishTitle': _title,
    },
  );
}

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

final class _MeasuredArtFile
    extends fs.ForwardingFileSystemEntity<fs.File, File>
    with fs.ForwardingFile {
  _MeasuredArtFile(this.delegate, this.onRead);
  @override final fs.File delegate;
  final void Function(int) onRead;
  @override fs.FileSystem get fileSystem => delegate.fileSystem;
  @override fs.File wrapFile(File delegate) => _MeasuredArtFile(fileSystem.file(delegate.path), onRead);
  @override fs.Directory wrapDirectory(Directory delegate) => fileSystem.directory(delegate.path);
  @override fs.Link wrapLink(Link delegate) => fileSystem.link(delegate.path);
  @override Future<Uint8List> readAsBytes() async {
    final bytes = await delegate.readAsBytes();
    onRead(bytes.length);
    return bytes;
  }
}
final class _ArtReads implements cache.FileSystem {
  _ArtReads(this.delegate, {this.heldFile, this.release, this.measure = false});
  final cache.FileSystem delegate;
  final String? heldFile;
  final Future<void>? release;
  final bool measure;
  final opened = <String>[];
  final dartReads = <String,int>{};
  final dartBytes = <String,int>{};

  @override
  Future<fs.File> createFile(String name) {
    opened.add(name);
    final pending = release;
    final f = name == heldFile && pending != null
        ? pending.then((_) => delegate.createFile(name))
        : delegate.createFile(name);
    if (!measure) return f;
    return f.then((file) => _MeasuredArtFile(file, (length) {
      dartReads.update(name, (n) => n+1, ifAbsent: () => 1);
      dartBytes.update(name, (n) => n+length, ifAbsent: () => length);
    }));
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

// The optional recording uses an entirely synthetic signed-in owner so the
// real compact controls can demonstrate list/favorite edits without touching
// Firebase, the signed-in user's account, or persistent storage.
final class _VideoAccount extends _GuestAccount {
  _VideoAccount(super.storage, super.dio);

  LibraryMembership membership = const (category: null, favorite: false);
  final edits = <LibraryMembership>[];

  @override
  bool get isSignedIn => true;
  @override
  String get accountUid => 'instant-video-fixture-user';
  @override
  Object get animeLibrarySessionIdentity => 'instant-video-fixture-session';
  @override
  AnimeWitcherAccountSnapshot get snapshot =>
      const AnimeWitcherAccountSnapshot(
        profile: AnimeWitcherProfile(
          documentId: 'instant-video-fixture-profile',
          uid: 'instant-video-fixture-user',
          userName: 'قارئ الأنمي',
          signInMethod: AnimeWitcherSignInMethod.email,
        ),
      );

  @override
  LibraryMembership? peekAnimeLibraryMembership(String url) => membership;

  @override
  AnimeLibraryRead startAnimeLibraryRead(String url) {
    final current = membership;
    return (
      category: Future.value((category: current.category)),
      membership: Future.value(current),
    );
  }

  @override
  AnimePageRead? startAnimePageRead(String url) => null;

  @override
  Future<int?> loadAnimeUserRating(String animeId) async => null;
}

final class _VideoController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

final class _VideoLibrary extends _EmptyLibrary {
  _VideoLibrary(this.account);
  final _VideoAccount account;

  @override
  Future<void> editNativeAnimePreviewMembership(
    MultimediaItem item, {
    required LibraryMembership previous,
    required LibraryMembership next,
    required bool Function() isCurrent,
  }) async {
    expect(isCurrent(), isTrue);
    expect(item.url, _url);
    expect(previous, account.membership);
    account.membership = next;
    account.edits.add(next);
  }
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
    final loading = pendingDetailsSeed(item);
    if (loading != null) return loading;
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

Finder _decodedArtwork(String url) => find.byElementPredicate((element) {
  final widget = element.widget;
  if (widget is! RawImage || widget.image == null) return false;
  // A banner's placeholder can itself mount a fully decoded portrait
  // FallbackPosterImage. Only count a frame owned by THIS artwork, not a
  // descendant image from the placeholder while the landscape still loads.
  return element.findAncestorWidgetOfExactType<FallbackPosterImage>()
          ?.imageUrl ==
      url;
});

Future<void> _waitForArtwork(
  WidgetTester tester,
  String url, {
  Finder? within,
}) async {
  final decoded = within == null
      ? _decodedArtwork(url)
      : find.descendant(of: within, matching: _decodedArtwork(url));
  for (var i = 0; i < 160 && decoded.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(decoded, findsWidgets, reason: 'The requested artwork must decode');
  await _frames(tester, 60);
  expect(decoded, findsWidgets, reason: 'The artwork must survive its fade-in');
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

Future<Color> _framePixel(WidgetTester tester, Offset global) async {
  final frame = find.byKey(_frame);
  final sample = global - tester.getTopLeft(frame);
  final boundary = tester.renderObject<RenderRepaintBoundary>(frame);
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData())!;
      final index = (sample.dy.floor() * image.width + sample.dx.floor()) * 4;
      return Color.fromARGB(
        bytes.getUint8(index + 3),
        bytes.getUint8(index),
        bytes.getUint8(index + 1),
        bytes.getUint8(index + 2),
      );
    } finally {
      image.dispose();
    }
  }))!;
}

Finder _loadingBars(Finder group) => find.descendant(
  of: group,
  matching: find.byType(ShimmerPlaceholder),
);

Future<Finder> _showInfoCard(WidgetTester tester) async {
  final card = find.byType(AnimeInformationSection);
  final detailsScroll = find
      .descendant(
        of: find.byType(DetailsDesktopHero),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(card, 180, scrollable: detailsScroll);
  await Scrollable.ensureVisible(tester.element(card), alignment: 0.5);
  // There may still be a loading shimmer; do not wait for endless animation.
  await _frames(tester, 8);
  final bounds = tester.getRect(card);
  expect(bounds.top, greaterThanOrEqualTo(0));
  expect(bounds.bottom, lessThanOrEqualTo(_viewport.height + 1));
  return card;
}

/// Record each Flutter raster at a fixed engine timestep. Only genuine
/// gesture/route frames enter the video; no tweened screenshots or mock UI.
final class _VideoFrames {
  _VideoFrames(this.tester, String path)
    : directory = Directory(path)..createSync(recursive: true);

  static const frameTime = Duration(microseconds: 33333);
  static const pixelRatio = 1.5;
  final WidgetTester tester;
  final Directory directory;
  final phases = <Map<String, Object>>[];
  int frame = 0;

  Duration get timestamp => frameTime * (frame + 1);

  void mark(String label) => phases.add({'frame': frame, 'label': label});

  Future<void> record(int count) async {
    for (var index = 0; index < count; index++) {
      await tester.pump(frameTime);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_frame),
      );
      final filename = 'frame_${frame.toString().padLeft(4, '0')}.png';
      final file = File('${directory.path}/$filename');
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: pixelRatio);
        try {
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await file.writeAsBytes(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          );
        } finally {
          image.dispose();
        }
      });
      frame++;
    }
  }

  Future<void> awaitArtwork(String url) async {
    final image = _decodedArtwork(url);
    for (var attempt = 0; attempt < 60 && image.evaluate().isEmpty; attempt++) {
      await record(1);
    }
    expect(image, findsWidgets, reason: 'Record real decoded banner art');
    await record(10);
  }

  Future<void> longPress(Finder target) async {
    final gesture = await tester.createGesture();
    await gesture.down(tester.getCenter(target), timeStamp: timestamp);
    // Eighteen frames contain the actual 500 ms long-press recognizer and
    // the first few opening frames, while the synthetic finger is still down.
    await record(18);
    expect(CardFlight.isAnimating.value, isTrue);
    expect(find.byKey(_previewMorph), findsOneWidget);
    await gesture.up(timeStamp: timestamp);
    await record(24);
    final route = ModalRoute.of(tester.element(find.byKey(_preview)))!;
    expect(CardFlight.isFlightRoute(route), isTrue);
    expect(route.animation!.isCompleted, isTrue);
  }

  Future<void> revealInfo() async {
    final target = find.byType(AnimeInformationSection);
    // Use a real finger drag. Render each move and the resulting inertial
    // settle. If the screen size needs it, animate an additional reveal
    // through the existing scrollable rather than inserting a raster cut.
    final gesture = await tester.createGesture();
    await gesture.down(
      Offset(_viewport.width / 2, _viewport.height * .76),
      timeStamp: timestamp,
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -24), timeStamp: timestamp);
      await record(1);
    }
    await gesture.up(timeStamp: timestamp);
    await record(16);
    if (target.evaluate().isEmpty) {
      final second = await tester.createGesture();
      await second.down(
        Offset(_viewport.width / 2, _viewport.height * .76),
        timeStamp: timestamp,
      );
      for (var i = 0; i < 6; i++) {
        await second.moveBy(const Offset(0, -28), timeStamp: timestamp);
        await record(1);
      }
      await second.up(timeStamp: timestamp);
      await record(14);
    }
    expect(target, findsOneWidget);
    final rect = tester.getRect(target);
    if (rect.top < 0 || rect.bottom > _viewport.height) {
      final reveal = Scrollable.ensureVisible(
        tester.element(target),
        alignment: 0.5,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
      await record(15);
      await reveal;
    }
    final bounds = tester.getRect(target);
    expect(bounds.top, greaterThanOrEqualTo(0));
    expect(bounds.bottom, lessThanOrEqualTo(_viewport.height + 1));
  }

  void finish() {
    // Metadata is tiny; avoid awaiting real file IO in the widget fake clock.
    File('${directory.path}/phases.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'fps': 30,
        'frames': frame,
        'seconds': frame / 30,
        'logicalViewport': [_viewport.width, _viewport.height],
        'capturePixelRatio': pixelRatio,
        'phases': phases,
      }),
    );
  }
}

typedef _Harness = ({
  ProviderContainer container,
  _HeldNative source,
  List<String> unexpectedRequests,
  _VideoAccount? videoAccount,
  _ArtReads artworkReads,
});

Future<_Harness> _openShelf(
  WidgetTester tester, {
  required bool warm,
  required String bannerFile,
  bool pendingWarmup = false,
  bool signedInVideo = false,
  Completer<void>? holdBanner,
  TargetPlatform platform = TargetPlatform.iOS,
  bool measureReads = false,
  bool fullSource = false,
}) async {
  tester.view.physicalSize = _viewport;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = platform;
  final oldArtworkFallback = artworkFallbackEnabled.value;
  final oldReachability = malArtworkUnreachable.value;
  final oldQuality = highQualityArtwork.value;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  highQualityArtwork.value = fullSource;
  imageCache
    ..clear()
    ..clearLiveImages();
  final originalFiles = posterCacheManager.store.fileSystem;
  final artworkReads = _ArtReads(
    originalFiles,
    heldFile: holdBanner == null ? null : bannerFile,
    release: holdBanner?.future,
    measure: measureReads,
  );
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
  final videoAccount = signedInVideo ? _VideoAccount(storage, dio) : null;
  final account = videoAccount ?? _GuestAccount(storage, dio);
  final card = _card();
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      dioClientProvider.overrideWithValue(dio),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      animeWitcherAccountControllerProvider.overrideWith(
        signedInVideo ? _VideoController.new : _GuestController.new,
      ),
      activeProviderProvider.overrideWithValue(source),
      extensionManagerProvider.overrideWith(() => _Manager(source)),
      downloadsProvider.overrideWith(_EmptyDownloads.new),
      watchHistoryProvider.overrideWith(_EmptyHistory.new),
      continueWatchingProvider.overrideWith(_EmptyContinue.new),
      libraryProvider.overrideWith(
        videoAccount == null ? _EmptyLibrary.new : () => _VideoLibrary(videoAccount),
      ),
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
        builder: (context, child) => RepaintBoundary(key: _frame, child: fullSource ? MediaQuery(data: MediaQuery.of(context).copyWith(devicePixelRatio:6), child: child!) : child!),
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
    videoAccount: videoAccount,
    artworkReads: artworkReads,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final capturePath = Platform.environment['AW_INSTANT_CAPTURE_DIR'];
  final videoPath = Platform.environment['AW_INSTANT_VIDEO_DIR'];
  final videoEnabled = videoPath != null && videoPath.isNotEmpty;
  late Directory artDirectory;
  late PathProviderPlatform originalPaths;
  late String bannerFile;
  late String posterFile;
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
    posterFile = (await posterCacheManager.getFileFromCache(_poster))!.file.path.split(Platform.pathSeparator).last;
    if ((capturePath != null && capturePath.isNotEmpty) || videoEnabled) {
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

  for (final (platform, hasBanner, fullSource) in const [
    (TargetPlatform.iOS, true, false),
    (TargetPlatform.windows, true, false),
    (TargetPlatform.iOS, false, false),
    (TargetPlatform.windows, false, false),
    (TargetPlatform.iOS, true, true),
  ]) {
    testWidgets('Quick preview retains real ${hasBanner ? 'banner' : 'poster crop'} pixels and disk policy ($platform fullSource=$fullSource)', (tester) async {
      final fixture = await _openShelf(tester, warm: hasBanner, bannerFile: bannerFile, pendingWarmup: !hasBanner, platform:platform, measureReads:true, fullSource:fullSource);
      final url = hasBanner ? _banner : _poster;
      final filename = hasBanner ? bannerFile : posterFile;
      final reads = fixture.artworkReads;
      final beforeReads = reads.dartReads[filename] ?? 0;
      final beforeBytes = reads.dartBytes[filename] ?? 0;
      final beforeOpens = reads.opened.where((name) => name == filename).length;
      await tester.longPress(find.byKey(_cardKey));
      await _frames(tester);
      if (!hasBanner) {
        expect(find.byKey(_previewBlankArtwork), findsOneWidget);
        expect(find.byKey(const ValueKey('quick-preview-poster-crop')), findsNothing);
        fixture.source.pending!.complete(_card().copyWith(description:_story));
        await _frames(tester);
      }
      final slot = find.byKey(_previewArtwork);
      await _waitForArtwork(tester, url, within:slot);
      final leaf = find.descendant(of:slot, matching:_artwork(url));
      final raw = find.descendant(of:slot, matching:_decodedArtwork(url));
      final display = tester.widget<FallbackPosterImage>(leaf);
      final octo = tester.widget<OctoImage>(find.descendant(of:leaf, matching:find.byType(OctoImage)));
      final provider = octo.image is ResizeImage ? (octo.image as ResizeImage).imageProvider : octo.image;
      final ordinary = CachedNetworkImageProvider(url, cacheManager:posterCacheManager);
      expect(provider,ordinary);
      expect(ordinary,provider);
      expect(provider.hashCode,ordinary.hashCode);
      final useNative = platform != TargetPlatform.windows && !fullSource;
      expect(provider is QueuedPosterImageProvider,useNative);
      if (provider is QueuedPosterImageProvider) expect(provider.reportProgress,isFalse);
      expect(display.quietNativeDisk,isTrue);
      expect(display.memCacheWidth == null,fullSource);
      expect(octo.fit,BoxFit.cover);
      expect(octo.alignment,hasBanner ? Alignment.center : const Alignment(0,-.2));
      expect(octo.fadeInDuration,const Duration(milliseconds:120));
      expect(octo.fadeOutDuration,Duration.zero);
      expect(octo.gaplessPlayback,isTrue);
      final frame = tester.widget<RawImage>(raw.first).image!;
      final budget = display.memCacheWidth ?? 500;
      final width = budget < 500 ? budget : 500;
      expect((frame.width,frame.height),(width,width));
      final decodedKey = await ResizeImage.resizeIfNeeded(display.memCacheWidth,null,ordinary).obtainKey(ImageConfiguration.empty);
      expect(imageCache.statusForKey(decodedKey).keepAlive,isTrue);
      final bounds = tester.getRect(slot);
      expect(tester.getRect(raw.first).width,greaterThanOrEqualTo(bounds.width-1));
      expect(tester.getRect(raw.first).height,greaterThanOrEqualTo(bounds.height-1));
      final comparison = (await tester.runAsync(() async {
        final encoded = await File('assets/images/anime4k_sample.jpg').readAsBytes();
        final codec = await ui.instantiateImageCodec(encoded,targetWidth:width,allowUpscaling:false);
        final reference = (await codec.getNextFrame()).image;
        try {
          final actual = Uint8List.sublistView((await frame.toByteData(format:ui.ImageByteFormat.rawRgba))!);
          final expected = Uint8List.sublistView((await reference.toByteData(format:ui.ImageByteFormat.rawRgba))!);
          return (actual:actual,expected:expected,encoded:encoded.length);
        } finally {reference.dispose(); codec.dispose();}
      }))!;
      expect(comparison.actual,comparison.expected);
      expect(reads.opened.where((name) => name == filename).length,greaterThan(beforeOpens));
      expect((reads.dartReads[filename]??0)-beforeReads,useNative?0:1);
      expect((reads.dartBytes[filename]??0)-beforeBytes,useNative?0:comparison.encoded);
      debugPrint('QUICK_PREVIEW ${platform.name} banner=$hasBanner full=$fullSource ${frame.width}x${frame.height} dartReads=${(reads.dartReads[filename]??0)-beforeReads} dartBytes=${(reads.dartBytes[filename]??0)-beforeBytes}');
      expect(fixture.unexpectedRequests,isEmpty);
      final panel = tester.getRect(find.byKey(_preview));
      await tester.tapAt(Offset(panel.left/2,panel.center.dy));
      await _frames(tester);
      expect(find.byKey(_preview),findsNothing);
      expect(find.byKey(_cardKey).hitTestable(),findsOneWidget);
      expect(find.byType(DetailsScreen),findsNothing);
      expect(fixture.source.fullCalls,0);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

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

  testWidgets(
    'Arabic Details keeps small rounded placeholders themed through a full sweep',
    (tester) async {
      final fixture = await _openShelf(
        tester,
        warm: false,
        bannerFile: bannerFile,
      );
      await tester.tap(find.byKey(_cardKey));
      await _frames(tester);
      final story = find.byKey(const ValueKey('details-story-loading'));
      final bars = _loadingBars(story);
      expect(bars, findsNWidgets(4));
      final rects = [for (var i = 0; i < 4; i++) tester.getRect(bars.at(i))];
      final storyRect = tester.getRect(story);
      expect(rects.map((bar) => bar.width).toSet(), hasLength(4));
      expect(rects.last.width, lessThan(rects.first.width * 0.75));
      for (var i = 0; i < 4; i++) {
        final bar = tester.widget<ShimmerPlaceholder>(bars.at(i));
        final shape = bar.shapeBorder as RoundedRectangleBorder;
        expect(
          shape.borderRadius.resolve(TextDirection.rtl).topRight.x,
          closeTo(rects[i].height / 2, 0.01),
        );
        expect(rects[i].right, closeTo(storyRect.right, 0.01));
        expect(rects[i].height, lessThan(10));
      }

      // The catalogue already knows the show type. Retain it between the
      // shorter pending season/status and ratings lines.
      final header = _loadingBars(
        find.byKey(const ValueKey('details-metadata-loading')),
      );
      final rating = _loadingBars(
        find.byKey(const ValueKey('details-metadata-rating-loading')),
      );
      final type = find.text('مسلسل');
      expect(header, findsOneWidget);
      expect(type, findsOneWidget);
      expect(rating, findsOneWidget);
      expect(tester.getRect(header).height, lessThan(9));
      expect(
        tester.getRect(rating).width,
        lessThan(tester.getRect(header).width),
      );
      expect(tester.getCenter(header).dy, lessThan(tester.getCenter(type).dy));
      expect(tester.getCenter(type).dy, lessThan(tester.getCenter(rating).dy));

      final colors = Theme.of(tester.element(story)).colorScheme;
      final base = colors.surfaceContainerHighest;
      final highlight = Color.alphaBlend(
        colors.primary.withValues(alpha: 0.16),
        base,
      );
      final observed = <Color>{};
      for (var i = 0; i < 9; i++) {
        // Span a full 1.5s cycle, including unmasked/unswept frames where the
        // old raw white group was visible.
        await tester.pump(const Duration(milliseconds: 190));
        final color = await _framePixel(tester, rects.first.center);
        observed.add(color);
        expect(color.r, inInclusiveRange(base.r - 0.01, highlight.r + 0.01));
        expect(color.g, inInclusiveRange(base.g - 0.01, highlight.g + 0.01));
        expect(color.b, inInclusiveRange(base.b - 0.01, highlight.b + 0.01));
      }
      expect(
        observed.length,
        greaterThan(1),
        reason: 'The themed sweep still moves',
      );
      expect(fixture.source.full.isCompleted, isFalse);
      await _capture(tester, capturePath, 'anime-details-rounded-skeleton-loading');

      final info = await _showInfoCard(tester);
      Rect infoLine(String field, [int index = 0]) => tester.getRect(
        _loadingBars(find.byKey(ValueKey('anime-info-loading-$field'))).at(index),
      );
      expect(tester.widget<AnimeInformationSection>(info).isLoading, isTrue);
      expect(infoLine('source').width, lessThan(infoLine('duration').width));
      expect(infoLine('start').width, greaterThan(infoLine('end').width));
      expect(infoLine('studio').height, lessThan(9));
      expect(
        infoLine('english-title', 1).width,
        lessThan(infoLine('english-title').width),
      );
      expect(
        infoLine('english-title').right,
        closeTo(infoLine('english-title', 1).right, 0.01),
      );
      await _capture(tester, capturePath, 'anime-details-rounded-info-loading');

      // Accessibility disables the sweep completely, but the underlying
      // shapes are the same themed color, not an unpainted white mask.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pump();
      await tester.ensureVisible(story);
      await _frames(tester, 5);
      final sample = tester.getRect(bars.first).center;
      expect(await _framePixel(tester, sample), base);
      expect(
        find.descendant(of: story, matching: find.byType(ShimmerSweep)),
        findsNothing,
      );
      expect(fixture.unexpectedRequests, isEmpty);

      fixture.source.full.complete(_completeInfo());
      await _frames(tester);
      expect(find.text(_story), findsWidgets);
      expect(story, findsNothing);
      expect(header, findsNothing);
      expect(rating, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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

    // The lower metadata card is part of the same live route while the
    // authoritative request is held. Known duration is immediately
    // readable; only the fields not present in the seed shimmer.
    final info = await _showInfoCard(tester);
    expect(tester.widget<AnimeInformationSection>(info).isLoading, isTrue);
    expect(find.descendant(of: info, matching: find.text('24 دقيقة')), findsOneWidget);
    const missingFields = ['source', 'start', 'end', 'studio', 'english-title'];
    for (final field in missingFields) {
      expect(find.byKey(ValueKey('anime-info-loading-$field')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('anime-info-loading-duration')), findsNothing);
    expect(fixture.source.full.isCompleted, isFalse);
    await _capture(tester, capturePath, 'instant-native-info-loading');

    fixture.source.full.complete(_completeInfo());
    await _frames(tester);
    await _showInfoCard(tester);
    expect(tester.widget<AnimeInformationSection>(info).isLoading, isFalse);
    for (final field in missingFields) {
      expect(find.byKey(ValueKey('anime-info-loading-$field')), findsNothing);
    }
    expect(find.descendant(of: info, matching: find.text('مانجا')), findsOneWidget);
    expect(find.descendant(of: info, matching: find.text('Bones')), findsOneWidget);
    await _capture(tester, capturePath, 'instant-native-info-loaded');
    expect(tester.takeException(), isNull);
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

  testWidgets('long press expands the card; backdrop shrinks it back without opening details', (
    tester,
  ) async {
    final bannerRelease = Completer<void>();
    addTearDown(() {
      if (!bannerRelease.isCompleted) bannerRelease.complete();
    });
    final fixture = await _openShelf(
      tester,
      warm: true,
      bannerFile: bannerFile,
      holdBanner: bannerRelease,
    );
    final originalCard = tester.getRect(find.byKey(_cardKey));
    await tester.longPress(find.byKey(_cardKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(CardFlight.isAnimating.value, isTrue);
    expect(find.byKey(_previewMorph), findsOneWidget);
    final openingShape = tester.getRect(find.byKey(_previewMorph));
    await _capture(tester, capturePath, 'native-preview-open-flight');
    await _frames(tester);
    expect(find.byKey(_preview), findsOneWidget);
    final previewRoute = ModalRoute.of(tester.element(find.byKey(_preview)))!;
    expect(CardFlight.isFlightRoute(previewRoute), isTrue);
    expect(previewRoute.animation!.isCompleted, isTrue);
    final settledShape = tester.getRect(find.byKey(_previewSummary));
    expect(openingShape.width, greaterThan(originalCard.width));
    expect(openingShape.width, lessThan(settledShape.width));
    expect(find.byType(DetailsScreen), findsNothing);
    expect(fixture.source.fullCalls, 0);
    expect(find.text(_title), findsWidgets);
    expect(find.text(_story), findsWidgets);

    // The metadata seed already names a banner, but its cached bytes are
    // deliberately held. The real source poster may participate in the
    // opening flight; the settled summary must not mount it as a temporary
    // portrait while the banner is still unavailable.
    final summary = find.byKey(_previewSummary);
    try {
      expect(
        find.descendant(of: summary, matching: _artwork(_banner)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: summary, matching: _artwork(_poster)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: summary,
          matching: find.byKey(_previewBlankArtwork),
        ),
        findsWidgets,
      );
      expect(_decodedArtwork(_banner), findsNothing);
      await _capture(tester, capturePath, 'native-preview-banner-pending');
    } finally {
      if (!bannerRelease.isCompleted) bannerRelease.complete();
    }
    await _waitForArtwork(tester, _banner);
    expect(
      find.descendant(of: summary, matching: _artwork(_poster)),
      findsNothing,
    );
    final bannerBounds = tester.getRect(find.byKey(_previewArtwork));
    final decodedBounds = tester.getRect(_decodedArtwork(_banner).first);
    expect(
      decodedBounds.width,
      greaterThanOrEqualTo(bannerBounds.width - 1),
      reason: 'A decoded landscape must cover the banner, not a portrait strip',
    );
    expect(tester.takeException(), isNull);
    await _capture(tester, capturePath, 'native-long-press-preview');

    final panel = tester.getRect(find.byKey(_preview));
    final backdropPoint = Offset(panel.left / 2, panel.center.dy);
    expect(panel.contains(backdropPoint), isFalse);
    await tester.tapAt(backdropPoint);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(CardFlight.isAnimating.value, isTrue);
    expect(find.byKey(_previewMorph), findsOneWidget);
    final closingShape = tester.getRect(find.byKey(_previewMorph));
    expect(closingShape.width, greaterThan(originalCard.width));
    expect(closingShape.width, lessThan(settledShape.width));
    await _capture(tester, capturePath, 'native-preview-dismiss-flight');
    await _frames(tester);
    expect(find.byKey(_preview), findsNothing);
    expect(find.byType(DetailsScreen), findsNothing);
    expect(find.byKey(_cardKey).hitTestable(), findsOneWidget);
    expect(fixture.source.fullCalls, 0);
    expect(CardFlight.isAnimating.value, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('missing banner is confirmed before displaying a full-bleed cropped poster', (
    tester,
  ) async {
    final fixture = await _openShelf(
      tester,
      warm: false,
      bannerFile: bannerFile,
      pendingWarmup: true,
    );
    await tester.longPress(find.byKey(_cardKey));
    await _frames(tester);
    final summary = find.byKey(_previewSummary);
    expect(summary, findsOneWidget);
    expect(
      find.descendant(of: summary, matching: find.byKey(_previewBlankArtwork)),
      findsOneWidget,
    );
    expect(find.descendant(of: summary, matching: _artwork(_poster)), findsNothing);
    expect(find.descendant(of: summary, matching: _artwork(_banner)), findsNothing);
    expect(fixture.source.fullCalls, 0);
    expect(fixture.source.pending!.isCompleted, isFalse);
    expect(fixture.source.seedCalls, greaterThan(0));

    // The actual metadata lookup confirms there is no banner. Only now may
    // the preview crop its poster into the SAME landscape artwork slot.
    fixture.source.pending!.complete(
      _card().copyWith(description: _story, tags: const ['أكشن', 'مغامرات']),
    );
    await _frames(tester);
    final artwork = find.byKey(_previewArtwork);
    final poster = find.descendant(of: artwork, matching: _artwork(_poster));
    expect(poster, findsOneWidget);
    expect(find.byKey(const ValueKey('quick-preview-poster-crop')), findsOneWidget);
    expect(tester.widget<FallbackPosterImage>(poster).fit, BoxFit.cover);
    await _waitForArtwork(tester, _poster, within: artwork);
    final decoded = find.descendant(
      of: artwork,
      matching: _decodedArtwork(_poster),
    );
    final bannerBounds = tester.getRect(artwork);
    final posterBounds = tester.getRect(decoded.first);
    expect(bannerBounds.width / bannerBounds.height, closeTo(16 / 9, 0.02));
    expect(posterBounds.width, greaterThanOrEqualTo(bannerBounds.width - 1));
    expect(posterBounds.height, greaterThanOrEqualTo(bannerBounds.height - 1));
    expect(find.descendant(of: summary, matching: _artwork(_banner)), findsNothing);
    expect(fixture.source.fullCalls, 0);
    await _capture(tester, capturePath, 'native-preview-no-banner-poster');

    final panel = tester.getRect(find.byKey(_preview));
    await tester.tapAt(Offset(panel.left / 2, panel.center.dy));
    await _frames(tester);
    expect(find.byKey(_preview), findsNothing);
    expect(fixture.source.fullCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final targetKey in [_previewArtwork, _previewTitle, _previewSynopsis]) {
    testWidgets(
      'tapping preview ${targetKey.value} expands directly to Details via CardFlight',
      (tester) async {
        final fixture = await _openShelf(
          tester,
          warm: true,
          bannerFile: bannerFile,
        );
        await tester.longPress(find.byKey(_cardKey));
        await _frames(tester);
        expect(fixture.source.fullCalls, 0);
        await _waitForArtwork(tester, _banner);
        final target = find.byKey(targetKey);
        await tester.ensureVisible(target);
        await _frames(tester, 8);
        expect(target.hitTestable(), findsOneWidget);
        await tester.tap(target);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final detail = find.byType(DetailsScreen, skipOffstage: false);
        expect(detail, findsOneWidget);
        final route = ModalRoute.of(tester.element(detail))!;
        expect(CardFlight.isFlightRoute(route), isTrue);
        expect(CardFlight.isAnimating.value, isTrue);
        if (targetKey == _previewArtwork) {
          await _capture(tester, capturePath, 'native-preview-to-details-flight');
        }
        await _frames(tester);
        expect(find.byType(DetailsDesktopHero), findsOneWidget);
        expect(fixture.source.fullCalls, 1);
        expect(fixture.source.full.isCompleted, isFalse);
        expect(find.text(_story), findsWidgets);
        fixture.source.full.complete(_seed());
        await _frames(tester);
        // The completed handoff retires the preview behind Details; Back
        // flies straight to the original live catalogue card.
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        expect(CardFlight.isAnimating.value, isTrue);
        if (targetKey == _previewArtwork) {
          await _capture(tester, capturePath, 'native-details-return-flight');
        }
        await _frames(tester);
        expect(find.byType(DetailsScreen), findsNothing);
        expect(find.byKey(_preview), findsNothing);
        expect(find.byKey(_cardKey).hitTestable(), findsOneWidget);
        expect(CardFlight.isAnimating.value, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'record actual compact preview, inline list and favorite, both CardFlight journeys and Details hydration',
    (tester) async {
      final fixture = await _openShelf(
        tester,
        warm: true,
        bannerFile: bannerFile,
        signedInVideo: true,
      );
      final account = fixture.videoAccount!;
      final source = fixture.source;
      final recorder = _VideoFrames(tester, videoPath!);
      final card = find.byKey(_cardKey);
      final summary = find.byKey(_previewSummary);
      final chooseList = find.byKey(const ValueKey('anime-preview-choose-list'));
      final favorite = find.byKey(const ValueKey('anime-preview-favorite'));
      final lists = find.byKey(const ValueKey('anime-preview-inline-lists'));

      recorder.mark('initial_shelf');
      final origin = tester.getRect(card);
      expect(_artwork(_banner), findsNothing);
      expect(source.fullCalls, 0);
      await recorder.record(24);

      recorder.mark('long_press_expand');
      await recorder.longPress(card);
      expect(
        find.descendant(of: summary, matching: _artwork(_poster)),
        findsNothing,
      );
      await recorder.awaitArtwork(_banner);
      expect(find.byType(DetailsScreen), findsNothing);
      expect(source.fullCalls, 0);
      final title = tester.widget<Text>(find.byKey(_previewTitle));
      final synopsis = tester.widget<Text>(find.byKey(_previewSynopsis));
      expect(title.maxLines, 1);
      expect(synopsis.maxLines, 5);
      expect(synopsis.style?.fontSize, 12);
      expect(find.byKey(const ValueKey('quick-preview-genres')), findsWidgets);
      for (final removed in ['9.21', '9.12', '2009', 'مكتمل', 'مسلسل']) {
        expect(
          find.descendant(of: summary, matching: find.text(removed)),
          findsNothing,
        );
      }
      expect(chooseList.hitTestable(), findsOneWidget);
      expect(favorite.hitTestable(), findsOneWidget);
      recorder.mark('compact_preview');
      await recorder.record(24);

      recorder.mark('expand_standard_lists');
      final pillWidth = tester.getRect(chooseList).width;
      await tester.tap(chooseList);
      await recorder.record(16);
      expect(lists, findsOneWidget);
      expect(tester.getRect(chooseList).width, closeTo(pillWidth, 1));
      await recorder.record(26);

      recorder.mark('select_watched');
      final watched = find.descendant(
        of: lists,
        matching: find.text('تمت مشاهدته'),
      );
      expect(watched.hitTestable(), findsOneWidget);
      await tester.tap(watched);
      await recorder.record(24);
      expect(account.membership.category, LibraryCategory.completed);
      expect(account.membership.favorite, isFalse);
      expect(account.edits, hasLength(1));
      // The inline panel intentionally stays open so the checked state is
      // visible; the same compact pill collapses it again.
      expect(lists, findsOneWidget);
      recorder.mark('collapse_standard_lists');
      await tester.tap(chooseList);
      await recorder.record(16);
      expect(lists, findsNothing);

      recorder.mark('toggle_favorite');
      await tester.tap(favorite);
      await recorder.record(24);
      expect(account.membership.favorite, isTrue);
      expect(account.membership.category, LibraryCategory.completed);
      expect(account.edits, hasLength(2));
      expect(fixture.unexpectedRequests, isEmpty);

      recorder.mark('dismiss_preview_to_card');
      final panel = tester.getRect(find.byKey(_preview));
      final backdrop = Offset(panel.left / 2, panel.center.dy);
      expect(panel.contains(backdrop), isFalse);
      await tester.tapAt(backdrop);
      await recorder.record(4);
      expect(CardFlight.isAnimating.value, isTrue);
      final morph = tester.getRect(find.byKey(_previewMorph));
      expect(morph.width, greaterThan(origin.width));
      expect(morph.width, lessThan(panel.width));
      await recorder.record(32);
      expect(find.byKey(_preview), findsNothing);
      expect(card.hitTestable(), findsOneWidget);
      expect(source.fullCalls, 0);

      recorder.mark('long_press_again');
      await recorder.longPress(card);
      await recorder.awaitArtwork(_banner);
      expect(
        find.descendant(of: chooseList, matching: find.text('تمت مشاهدته')),
        findsWidgets,
      );
      await recorder.record(20);

      recorder.mark('tap_story_direct_details');
      await tester.tap(find.byKey(_previewSynopsis));
      await recorder.record(4);
      final detail = find.byType(DetailsScreen, skipOffstage: false);
      expect(detail, findsOneWidget);
      expect(CardFlight.isFlightRoute(ModalRoute.of(tester.element(detail))), isTrue);
      expect(CardFlight.isAnimating.value, isTrue);
      await recorder.record(24);
      expect(source.fullCalls, 1);
      expect(source.full.isCompleted, isFalse);
      expect(find.text('9.21'), findsWidgets);
      expect(find.text('9.12'), findsWidgets);
      expect(find.text(_story), findsWidgets);
      await recorder.awaitArtwork(_banner);
      recorder.mark('seeded_details');
      await recorder.record(24);

      recorder.mark('scroll_to_pending_metadata');
      await recorder.revealInfo();
      final info = find.byType(AnimeInformationSection);
      expect(tester.widget<AnimeInformationSection>(info).isLoading, isTrue);
      expect(find.byKey(const ValueKey('anime-info-loading-source')), findsOneWidget);
      expect(find.descendant(of: info, matching: find.text('24 دقيقة')), findsOneWidget);
      recorder.mark('metadata_skeleton');
      await recorder.record(30);

      recorder.mark('authoritative_metadata_arrives');
      source.full.complete(_completeInfo());
      await recorder.record(24);
      expect(tester.widget<AnimeInformationSection>(info).isLoading, isFalse);
      expect(find.byKey(const ValueKey('anime-info-loading-source')), findsNothing);
      expect(find.descendant(of: info, matching: find.text('Bones')), findsOneWidget);
      await recorder.record(24);

      recorder.mark('back_flight_to_original_card');
      await tester.binding.handlePopRoute();
      await recorder.record(4);
      expect(CardFlight.isAnimating.value, isTrue);
      await recorder.record(24);
      expect(find.byType(DetailsScreen), findsNothing);
      expect(find.byKey(_preview), findsNothing);
      expect(card.hitTestable(), findsOneWidget);
      expect(CardFlight.isAnimating.value, isFalse);
      recorder.mark('returned_shelf');
      await recorder.record(18);
      expect(tester.takeException(), isNull);
      expect(account.edits, hasLength(2));
      recorder.finish();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !videoEnabled,
  );
}
