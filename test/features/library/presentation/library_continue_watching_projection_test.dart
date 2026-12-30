import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:octo_image/octo_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
// This exercises the existing Material build of the real Home route.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _rowCount = 256;
const _updates = 12;
const _art = 'https://resume-fixture.invalid/cached.png';
const _expectedProjectionReuse = true;
const _witness = bool.fromEnvironment('AW_C26_RESUME_WITNESS');
const _boundaryKey = ValueKey('resume-offline-arabic-frame');

String _url(int index) =>
    'https://animewitcher.com/watch/resume-fixture-$index';
String _episodeUrl(int index) => 'resume-fixture-$index|episode-3';

MultimediaItem _item(int index) => MultimediaItem(
  title: 'عنوان للمتابعة $index',
  url: _url(index),
  posterUrl: _art,
  contentType: MultimediaContentType.anime,
);

final class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

final class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _Secure extends SecureTokenStorage {
  _Secure(super.storage);

  @override
  Future<String?> read(String key) async => null;
}

final class _Source extends AnimeWitcherNativeProvider {
  _Source(
    StorageService storage,
    List<String> unexpected,
    List<String> homeLayoutRequests,
  ) : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                if (options.uri.path.endsWith('/Settings/home_sections2')) {
                  homeLayoutRequests.add(options.uri.pathSegments.last);
                  handler.resolve(
                    Response<Object?>(
                      requestOptions: options,
                      statusCode: 200,
                      data: const {
                        'fields': {
                          'sections': {
                            'arrayValue': {
                              'values': [
                                {
                                  'mapValue': {
                                    'fields': {
                                      'title': {'stringValue': 'أكمل المشاهدة'},
                                      'type': {'stringValue': 'continue_watching'},
                                    },
                                  },
                                },
                              ],
                            },
                          },
                        },
                      },
                    ),
                  );
                  return;
                }
                unexpected.add(options.path);
                handler.reject(DioException(requestOptions: options));
              },
            ),
          ),
        SettingsRepository(storage),
      );

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async =>
      const MangaLatestChapterPage(items: [], nextOffset: 0, hasMore: false);

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async => const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
}

class _MutableStorage extends StorageService {
  final rows = [
    <String, dynamic>{'url': _url(1), 'title': 'test', 'position': 9},
  ];
  @override
  List<Map<String, dynamic>> getContinueWatching() => rows;
}

Future<Uint8List> _png() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const Color(0xff4972b3), BlendMode.src);
  canvas.drawCircle(
    const Offset(520, 205),
    170,
    ui.Paint()..color = const Color(0xffdfa9b7),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(800, 420);
  picture.dispose();
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
  }
}

Future<String> _hash(WidgetTester tester) async {
  final render = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  return (await tester.runAsync(() async {
    final image = await render.toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 70));
  }
}

/// Drain the real cache/Hive/worker operation while the widget test can
/// still pump work queued in its fake-async zone.
Future<void> _finishIoWithPumps(
  WidgetTester tester,
  String label,
  Future<void> Function() operation,
) async {
  var done = false;
  Object? failure;
  StackTrace? failureStack;
  late Stopwatch elapsed;
  final started = await tester.runAsync(() async {
    elapsed = Stopwatch()..start();
    unawaited(Future<void>.sync(operation).then<void>((_) {
      done = true;
    }, onError: (Object error, StackTrace stack) {
      failure = error;
      failureStack = stack;
      done = true;
    }));
    return true;
  });
  expect(started, isTrue, reason: 'Could not start cleanup: $label');
  const budget = Duration(seconds: 10);
  while (!done && elapsed.elapsed < budget) {
    await tester.pump(const Duration(milliseconds: 10));
    if (!done) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
  }
  elapsed.stop();
  if (!done) {
    throw TimeoutException('Resume fixture cleanup timed out: $label', budget);
  }
  if (failure != null) {
    Error.throwWithStackTrace(failure!, failureStack!);
  }
}

Finder _card(int index) {
  final url = _url(index);
  return find.byWidgetPredicate(
    (widget) =>
        widget is ContinueWatchingCard && widget.historyItem.item.url == url,
    description: 'Continue Watching card for $url',
  );
}

Future<int> _readyWidth(WidgetTester tester, int index) async {
  final images = find.descendant(
    of: _card(index),
    matching: find.byWidgetPredicate(
      (widget) => widget is RawImage && widget.image != null,
    ),
  );
  for (var i = 0; i < 80; i++) {
    if (images.evaluate().length == 1) {
      return tester.widget<RawImage>(images).image!.width;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  fail('Cached image did not render for the current resume entry.');
}

void main() {
  test('storage overrides may edit and reuse their own lists', () {
    final storage = _MutableStorage();
    final account = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: _Secure(storage),
    );
    final repository = HistoryRepository(storage, account);

    final first = repository.getContinueWatching();
    storage.rows.single['position'] = 19;
    final next = repository.getContinueWatching();
    expect(first.single.position, 9);
    expect(next.single.position, 19);
    expect(next, isNot(same(first)));
  });

  testWidgets('Arabic Home reuses only unchanged Hive resume projections', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(585, 990);
    tester.view.devicePixelRatio = 1.5;
    final paths = PathProviderPlatform.instance;
    final visibility = VisibilityDetectorController.instance.updateInterval;
    final quality = highQualityArtwork.value;
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    highQualityArtwork.value = true;
    addTearDown(() {
      PathProviderPlatform.instance = paths;
      tester.view.reset();
      VisibilityDetectorController.instance.notifyNow();
      VisibilityDetectorController.instance.updateInterval = visibility;
      highQualityArtwork.value = quality;
      imageCache
        ..clear()
        ..clearLiveImages();
    });

    final fixture = await tester.runAsync(() async {
      final temp = await Directory.systemTemp.createTemp('aw-resume-route-');
      PathProviderPlatform.instance = _Paths(temp.path);
      final worker = DownloadPersistenceWorker.forDirectory(
        temp.path,
        documentsDirectory: temp.path,
      );
      final storage = StorageService(downloadPersistenceWorker: worker);
      await storage.init();
      final cache = DefaultCacheManager();
      await cache.putFile(
        _art,
        await _png(),
        fileExtension: 'png',
        maxAge: const Duration(hours: 1),
      );
      final font = FontLoader('Readex Pro')
        ..addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
        );
      await font.load();
      await storage.recordHistoryOpen(_item(0));
      for (var i = 0; i < _rowCount; i++) {
        await storage.saveContinueWatchingProgress(
          _item(i),
          10000 + i,
          40000,
          lastEpisodeUrl: _episodeUrl(i),
          season: 1,
          episode: 3,
          episodeTitle: 'لقاء',
          episodePosterUrl: _art,
          timestamp: 1000 + i,
        );
      }
      return (temp: temp, worker: worker, storage: storage, cache: cache);
    });
    final storage = fixture!.storage;
    ProviderContainer? cleanupContainer;
    GoRouter? cleanupRouter;
    var bodyFailed = false;
    try {
      final unexpected = <String>[];
      final homeLayoutRequests = <String>[];
      final source = _Source(storage, unexpected, homeLayoutRequests);
      final account = AnimeWitcherAccountService(
        storage: storage,
        secureStorage: _Secure(storage),
      );
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
          extensionManagerProvider.overrideWithValue([source]),
          activeProviderProvider.overrideWithValue(source),
          mangaHasOwnTabProvider.overrideWithValue(false),
          deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
          homeMalRankingPageProvider.overrideWith(
            (_, _) async =>
                const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false),
          ),
        ],
      );
      cleanupContainer = container;
      final details = <String>[];
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
          GoRoute(
            path: '/details',
            pageBuilder: (_, state) {
              final extra = state.extra! as DetailsRouteExtra;
              final item = extra.item;
              details.add(item.url);
              final child = Scaffold(body: Text('تفاصيل ${item.title}'));
              final flight = extra.flight;
              return flight == null
                  ? MaterialPage<void>(key: state.pageKey, child: child)
                  : CardFlightPage<void>(
                      flight: flight,
                      detailPage: true,
                      key: state.pageKey,
                      child: child,
                    );
            },
          ),
        ],
      );
      cleanupRouter = router;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('ar'),
            theme: ThemeData(fontFamily: 'Readex Pro'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) =>
                RepaintBoundary(key: _boundaryKey, child: child),
          ),
        ),
      );
      await _paint(tester);
      const firstIndex = _rowCount - 1;
      expect(find.byType(ContinueWatchingSection), findsOneWidget);
      expect(_card(firstIndex), findsOneWidget);
      final highWidth = await _readyWidth(tester, firstIndex);
      final frame = await _hash(tester);
      final initial = container.read(continueWatchingProvider);
      var previous = initial;
      final raw = storage.getContinueWatching();
      expect(initial.map((entry) => entry.item.url), [
        for (var i = firstIndex; i >= 0; i--) _url(i),
      ]);

      var projected = 0;
      var replacements = 0;
      var lastSection = tester.widget<ContinueWatchingSection>(
        find.byType(ContinueWatchingSection),
      );
      final revision = container.read(accountDataRevisionProvider.notifier);
      for (var i = 0; i < _updates; i++) {
        revision.bump();
        await tester.pump();
        final next = container.read(continueWatchingProvider);
        expect(next, hasLength(_rowCount));
        expect(storage.getContinueWatching(), same(raw));
        for (var row = 0; row < _rowCount; row++) {
          if (!identical(next[row], previous[row])) projected++;
        }
        final section = tester.widget<ContinueWatchingSection>(
          find.byType(ContinueWatchingSection),
        );
        if (!identical(section, lastSection)) replacements++;
        lastSection = section;
        previous = next;
      }
      expect(projected, _expectedProjectionReuse ? 0 : _rowCount * _updates);
      expect(replacements, _expectedProjectionReuse ? 0 : _updates);
      final postSync = await _hash(tester);
      expect(postSync, frame);
      if (_expectedProjectionReuse) {
        expect(() => raw.clear(), throwsUnsupportedError);
        expect(() => raw.first['position'] = -1, throwsUnsupportedError);
        expect(() => previous[0] = previous[1], throwsUnsupportedError);
      }

      // The visual quality setting is independent of the retained history list.
      highQualityArtwork.value = false;
      await _paint(tester);
      final standardImage = find.descendant(
        of: _card(firstIndex),
        matching: find.byType(OctoImage),
      );
      final standardLeaf = tester.widget<OctoImage>(standardImage);
      expect(standardLeaf.image, isA<ResizeImage>());
      final standardWidth = (standardLeaf.image as ResizeImage).width!;
      expect(standardWidth, lessThan(highWidth));
      await _paint(tester);
      final standard = await _hash(tester);

      // Persist through the production notifier, then ensure the edited entry
      // moves to the front, including its episode-specific keys and fields.
      final actions = container.read(continueWatchingProvider.notifier);
      await tester.runAsync(
        () => actions.saveProgress(
          _item(0),
          23000,
          40000,
          lastEpisodeUrl: _episodeUrl(0),
          season: 1,
          episode: 3,
          episodeTitle: 'بداية جديدة',
          episodePosterUrl: _art,
        ),
      );
      await _paint(tester);
      final edited = container.read(continueWatchingProvider);
      expect(edited, isNot(same(previous)));
      expect(edited.first.item.url, _url(0));
      expect(edited.first.position, 23000);
      expect(initial.last.position, 10000);
      final persisted = Hive.box<dynamic>(StorageService.kContinueWatchingBox);
      expect(persisted.get(_url(0))['position'], 23000);
      expect(persisted.get('EP_${_episodeUrl(0)}')['position'], 23000);
      expect(_card(0), findsOneWidget);
      await _readyWidth(tester, 0);
      final afterEdit = await _hash(tester);
      expect(afterEdit, isNot(standard));

      final context = tester.element(_card(0));
      final l10n = AppLocalizations.of(context)!;
      expect(_card(0).hitTestable(), findsOneWidget);
      await tester.longPress(_card(0));
      await _paint(tester);
      const previewKey = ValueKey('continue-watching-preview');
      final preview = find.byKey(previewKey, skipOffstage: false);
      expect(preview, findsOneWidget);
      final previewRoute = ModalRoute.of(tester.element(preview))!;
      // CardFlight deliberately suppresses input until its spring concludes.
      // The paint helper covers 420ms, not the route's full open transition.
      for (var i = 0;
          i < 100 && previewRoute.animation?.isCompleted != true;
          i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(previewRoute.isCurrent, isTrue);
      expect(previewRoute.animation?.isCompleted, isTrue);
      final detailAction = find.descendant(
        of: preview,
        matching: find.text(l10n.viewDetails),
      );
      expect(detailAction.hitTestable(), findsOneWidget);
      await tester.tap(detailAction);
      await _paint(tester);
      expect(details, [_url(0)]);
      final detailsTitle = find.text('تفاصيل ${_item(0).title}');
      expect(detailsTitle, findsOneWidget);
      final detailRoute = ModalRoute.of(tester.element(detailsTitle))!;
      for (var i = 0;
          i < 100 && detailRoute.animation?.isCompleted != true;
          i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(detailRoute.isCurrent, isTrue);
      expect(detailRoute.animation?.isCompleted, isTrue);
      // The landing adopts and removes the outgoing popup post-frame.
      await tester.pump();
      expect(preview, findsNothing);
      expect(detailsTitle.hitTestable(), findsOneWidget);
      router.pop();
      await _paint(tester);
      final exitingTitle = find.text(
        'تفاصيل ${_item(0).title}',
        skipOffstage: false,
      );
      for (var i = 0; i < 100 && exitingTitle.evaluate().isNotEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(exitingTitle, findsNothing);
      expect(preview, findsNothing);
      expect(_card(0), findsOneWidget);
      expect(_card(0).hitTestable(), findsOneWidget);
      await _readyWidth(tester, 0);
      final afterBack = await _hash(tester);

      await tester.runAsync(() => actions.completeForItem(_item(0)));
      await _paint(tester);
      expect(_card(0), findsNothing);
      expect(_card(firstIndex), findsOneWidget);
      expect(persisted.get(_url(0)), isNull);
      expect(persisted.get('EP_${_episodeUrl(0)}'), isNull);
      expect(container.read(watchHistoryProvider).single.item.url, _url(0));
      expect(account.isSignedIn, isFalse);
      expect(homeLayoutRequests, ['home_sections2']);
      expect(unexpected, isEmpty);
      final afterComplete = await _hash(tester);
      if (_witness) {
        // Matched A/B prints only deterministic scoped work and pixel digests.
        // ignore: avoid_print
        print(
          'C26_RESUME projected=$projected section=$replacements '
          'decode=$highWidth/$standardWidth frames='
          '${[frame, postSync, standard, afterEdit, afterBack, afterComplete]}',
        );
      }
    } catch (_) {
      bodyFailed = true;
      rethrow;
    } finally {
      Object? cleanupError;
      StackTrace? cleanupStack;
      Future<bool> attempt(
        String label,
        Future<void> Function() step, {
        bool real = false,
      }) async {
        debugPrintSynchronously('RESUME_CLEANUP begin $label');
        try {
          if (real) {
            await _finishIoWithPumps(tester, label, step);
          } else {
            await step();
          }
          debugPrintSynchronously('RESUME_CLEANUP done $label');
          return true;
        } catch (error, stack) {
          debugPrintSynchronously('RESUME_CLEANUP failed $label: $error\n$stack');
          cleanupError ??= error;
          cleanupStack ??= stack;
          return false;
        }
      }
      try {
        await attempt(
          'unmount',
          () => tester.pumpWidget(const SizedBox.shrink()),
        );
        await attempt('router', () async { cleanupRouter?.dispose(); });
        await attempt('container', () async { cleanupContainer?.dispose(); });
        await attempt('image owners', () async {
          VisibilityDetectorController.instance.notifyNow();
          imageCache..clear()..clearLiveImages();
          await tester.pump();
        });
        // Home's real layout fetch queues a settings write. Drain its lock
        // while the widget clock can still service all pending callbacks.
        final settingsDrained = await attempt(
          'settings flush',
          () => Hive.box<dynamic>(StorageService.kSettingsBox).flush(),
          real: true,
        );
        final cacheClosed = await attempt('cache close', fixture.cache.dispose, real: true);
        final workerClosed = await attempt('worker close', fixture.worker.close, real: true);
        final hiveClosed = await attempt('Hive close', Hive.close, real: true);
        if (settingsDrained && cacheClosed && workerClosed && hiveClosed) {
          await attempt('temp delete', () async {
            await fixture.temp.delete(recursive: true);
          }, real: true);
        } else {
          // Do not delete the disposable fixture while outstanding I/O owns
          // it. Fail explicitly after attempting all independent closures.
          debugPrintSynchronously('RESUME_CLEANUP retained temp after unsuccessful close');
        }
      } finally {
        PathProviderPlatform.instance = paths;
      }
      if (cleanupError != null && !bodyFailed) {
        Error.throwWithStackTrace(cleanupError!, cleanupStack!);
      }
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.android}),
      timeout: const Timeout(Duration(minutes: 2)));
}
