import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_layout_widgets.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

final class _Catalog extends AnimeWitcherProvider {
  static const id = 'episodes.test';
  final details = Completer<MultimediaItem>();
  final episodes = Completer<List<Episode>>();
  int detailsReads = 0;
  int episodeReads = 0;

  @override
  String get packageName => id;
  @override
  String get name => 'Test catalog';
  @override
  String get mainUrl => 'https://episodes.test';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<MultimediaItem> getDetails(String url) {
    detailsReads++;
    return details.future;
  }

  @override
  Future<List<Episode>> getEpisodes(String url) {
    episodeReads++;
    return episodes.future;
  }

  @override
  Future<List<MultimediaItem>> search(String query, {CancelToken? cancelToken}) async =>
      const [];
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];
}

final class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      key == 'cinematic_anime_details' ? true as T : defaultValue;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;

  @override
  int getPosition(String url) => 0;

  @override
  int getEpisodePosition(String url, {String? mainUrl, int? season, int? episode}) => 0;

  @override
  int getEpisodeDuration(String url, {String? mainUrl, int? season, int? episode}) => 0;
}

final class _Library extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  @override
  bool isFavorite(String url, {String? providerId}) => false;

  @override
  LibraryCategory? itemCategory(String url, {String? providerId, bool manga = false}) =>
      null;
}

final class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

final class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

final class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => {};
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

final class _Sort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;
}

final class _Watch extends Fake implements EpisodeWatchRepository {
  @override
  bool isWatched(String mainUrl, Episode episode) => false;

  @override
  bool? getExplicitState(String mainUrl, Episode episode) => null;

  @override
  Future<void> reconcileWithCloud(String mainUrl, Iterable<Episode> episodes) async {}
}

enum _Outcome { rows, empty, failure }

void main() {
  late Directory historyDirectory;
  late Box<dynamic> historyBox;
  late Box<dynamic> continueWatchingBox;

  setUpAll(() async {
    historyDirectory = await Directory.systemTemp.createTemp(
      'cinematic-episode-history-',
    );
    // The actual EpisodeCard reads the HistoryRepository synchronously, so
    // seed real, empty Hive boxes rather than substituting its provider.
    historyBox = await Hive.openBox<dynamic>(
      'episode_fixture_history',
      path: historyDirectory.path,
    );
    continueWatchingBox = await Hive.openBox<dynamic>(
      'episode_fixture_continue_watching',
      path: historyDirectory.path,
    );
    await loadArabicSurfaceFonts();
  });

  tearDownAll(() async {
    await historyBox.close();
    await continueWatchingBox.close();
    await historyDirectory.delete(recursive: true);
  });

  for (final outcome in _Outcome.values) {
    testWidgets('cinematic CardFlight keeps episode loading until ${outcome.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1040);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const secure = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(secure, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(secure, null));

      final catalog = _Catalog();
      final item = MultimediaItem(
        title: 'تجربة الحلقات',
        url: 'https://episodes.test/${outcome.name}',
        posterUrl: '',
        provider: _Catalog.id,
        contentType: MultimediaContentType.anime,
      );
      final provider = detailsControllerProvider(detailsControllerKey(item));
      final storage = _Storage()
        ..debugBindHistoryBoxes(
          history: historyBox,
          continueWatching: continueWatchingBox,
        );
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          itemSourceProvider(_Catalog.id).overrideWithValue(catalog),
          libraryProvider.overrideWith(_Library.new),
          watchHistoryProvider.overrideWith(_History.new),
          episodeWatchRepositoryProvider.overrideWithValue(_Watch()),
          episodeSortAscendingProvider.overrideWith(_Sort.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
        ],
      );
      addTearDown(container.dispose);
      const open = ValueKey('open-cinematic-episodes');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: Builder(
                  builder: (context) => TextButton(
                    key: open,
                    onPressed: () => CardFlight.run(
                      context,
                      () => Navigator.of(context).push<void>(
                        CardFlight.route<void>(
                          builder: (_) => DetailsScreen(item: item),
                        ),
                      ),
                    ),
                    child: const Text('افتح صفحة الأنمي'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(open));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final screen = find.byType(DetailsScreen, skipOffstage: false);
      expect(CardFlight.isFlightRoute(ModalRoute.of(tester.element(screen))), isTrue);
      expect(catalog.detailsReads, 1);
      expect(catalog.episodeReads, 0);
      final list = find.byType(SliverDetailsEpisodeList, skipOffstage: false);
      Widget? placeholder() =>
          tester.widget<SliverDetailsEpisodeList>(list).bodyPlaceholder;
      final empty = find.text('لا توجد حلقات متاحة', skipOffstage: false);
      final failure = find.text('تعذر تحميل الحلقات', skipOffstage: false);
      void expectSkeleton() {
        expect(placeholder(), isA<SliverSemantics>());
        expect(empty, findsNothing);
        expect(failure, findsNothing);
      }
      expectSkeleton();

      // Metadata lands before the staged CardFlight request has even started.
      // The empty list at the controller boundary is only a deferred sentinel.
      catalog.details.complete(item.copyWith(description: 'وصف الأنمي.'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final deferred = container.read(provider);
      expect(deferred.details.hasValue, isTrue);
      expect(deferred.episodes.asData?.value, isEmpty);
      expect(deferred.episodeCatalogDeferred, isTrue);
      expect(catalog.episodeReads, 0);
      expectSkeleton();

      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(catalog.episodeReads, 1);
      expect(container.read(provider).episodes.isLoading, isTrue);
      expect(container.read(provider).episodeCatalogDeferred, isFalse);
      expectSkeleton();

      switch (outcome) {
        case _Outcome.rows:
          catalog.episodes.complete([
            Episode(name: 'الحلقة الأولى', url: '${item.url}/1', episode: 1),
          ]);
        case _Outcome.empty:
          catalog.episodes.complete(const []);
        case _Outcome.failure:
          catalog.episodes.completeError(StateError('catalog unavailable'));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      switch (outcome) {
        case _Outcome.rows:
          expect(placeholder(), isNull);
          expect(container.read(provider).episodes.value, hasLength(1));
          expect(empty, findsNothing);
        case _Outcome.empty:
          expect(placeholder(), isA<SliverToBoxAdapter>());
          expect(empty, findsOneWidget);
          expect(failure, findsNothing);
        case _Outcome.failure:
          expect(placeholder(), isA<SliverToBoxAdapter>());
          expect(failure, findsOneWidget);
          expect(empty, findsNothing);
          final retry = find.ancestor(
            of: find.text('إعادة المحاولة'),
            matching: find.byWidgetPredicate((widget) => widget is FilledButton),
          );
          final downloads = find.ancestor(
            of: find.text('التنزيلات'),
            matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
          );
          Future<void> verifyFailureActions() async {
            for (final action in [retry, downloads]) {
              expect(action, findsOneWidget);
              await tester.ensureVisible(action);
              await tester.pump();
              expect(action.hitTestable(), findsOneWidget);
            }
            expect(tester.takeException(), isNull);
          }

          // The error must remain readable and both recovery actions
          // reachable with normal or enlarged real application text.
          await verifyFailureActions();
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pump();
          await verifyFailureActions();
      }
      expect(catalog.episodeReads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }
}
